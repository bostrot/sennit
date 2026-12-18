import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../data/chat_repository.dart';
import '../../data/group_photo_editor.dart';
import 'nickname_dialog.dart';

/// Edge of the square a group picture is uploaded at: sharp in a profile's
/// 96dp circle on a dense screen, small enough for any bridge to take.
const int kGroupPhotoSize = 512;

/// Whether [chat]'s picture can be changed from here, by this user.
bool canEditGroupPhoto(ChatRepository repository, Chat chat) =>
    chat.isGroup &&
    switch (repository) {
      final GroupPhotoEditor editor => editor.canChangeGroupPhoto(chat.id),
      _ => false,
    };

/// The small camera button on a group's picture in its chat info.
///
/// Only built where [canEditGroupPhoto] says yes, so a member without the
/// power level never sees a control that would be refused.
class GroupPhotoButton extends ConsumerStatefulWidget {
  const GroupPhotoButton({super.key, required this.chat, this.pickPhoto});

  final Chat chat;

  /// Picks the new picture; the photo library, or a file on a desktop, when
  /// null.
  final NicknamePhotoPicker? pickPhoto;

  @override
  ConsumerState<GroupPhotoButton> createState() => _GroupPhotoButtonState();
}

class _GroupPhotoButtonState extends ConsumerState<GroupPhotoButton> {
  bool _busy = false;

  /// The picture the group itself has, under any nickname picture of the
  /// user's own: that is the one "Remove" takes away.
  bool get _hasPhoto {
    final repository = ref.read(chatRepositoryProvider);
    final url =
        widget.chat.roomIds
            .map(repository.chatForRoom)
            .whereType<Chat>()
            .firstOrNull
            ?.avatarUrl ??
        widget.chat.avatarUrl;
    return url != null && !url.startsWith('data:');
  }

  Future<void> _open() async {
    final l10n = context.l10n;
    final remove = await showWeftPanel<bool>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                l10n.groupPhotoChange,
                style: context.text.titleMedium,
              ),
              subtitle: Text(l10n.groupPhotoEveryone),
            ),
            ListTile(
              key: const ValueKey('group-photo-choose'),
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(l10n.groupPhotoChoose),
              onTap: () => Navigator.of(context).pop(false),
            ),
            if (_hasPhoto)
              ListTile(
                key: const ValueKey('group-photo-remove'),
                leading: Icon(
                  Icons.hide_image_outlined,
                  color: context.colors.error,
                ),
                title: Text(
                  l10n.groupPhotoRemove,
                  style: TextStyle(color: context.colors.error),
                ),
                onTap: () => Navigator.of(context).pop(true),
              ),
          ],
        ),
      ),
    );
    if (remove == null || !mounted) return;
    Uint8List? png;
    if (!remove) {
      setState(() => _busy = true);
      try {
        final bytes = await (widget.pickPhoto ?? pickAvatarPhoto)();
        if (bytes == null) {
          if (mounted) setState(() => _busy = false);
          return;
        }
        png = await squareAvatarPng(bytes, size: kGroupPhotoSize);
      } on Object catch (error) {
        debugPrint('weft: group photo pick failed: $error');
      }
      if (!mounted) return;
      if (png == null) {
        setState(() => _busy = false);
        showWeftMessage(context, l10n.nicknamePhotoFailed);
        return;
      }
    }
    await _apply(png);
  }

  Future<void> _apply(Uint8List? png) async {
    if (ref.read(chatRepositoryProvider) case final GroupPhotoEditor editor) {
      await _applyWith(editor, png);
    }
  }

  Future<void> _applyWith(GroupPhotoEditor editor, Uint8List? png) async {
    final l10n = context.l10n;
    setState(() => _busy = true);
    String message;
    try {
      await editor.setGroupPhoto(widget.chat.id, png);
      message = png == null ? l10n.groupPhotoRemoved : l10n.groupPhotoChanged;
    } on GroupPhotoRejectedException catch (error) {
      debugPrint('weft: ${error.network.label} refused a group photo');
      message = l10n.groupPhotoRefused(error.network.label);
    } on Object catch (error) {
      debugPrint('weft: group photo change failed: ${error.runtimeType}');
      message = l10n.groupPhotoFailed;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    showWeftMessage(context, message);
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 36,
      child: IconButton.filledTonal(
        key: const ValueKey('group-photo-edit'),
        tooltip: context.l10n.groupPhotoChange,
        padding: EdgeInsets.zero,
        iconSize: 18,
        onPressed: _busy ? null : _open,
        icon: _busy
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.photo_camera_outlined),
      ),
    );
  }
}

/// The red "Leave group" row at the end of a group's chat info.
///
/// Leaving goes through [ChatRepository.deleteChat], the same leave-and-forget
/// the inbox's delete does, after a dialog that says so.
class LeaveGroupTile extends ConsumerWidget {
  const LeaveGroupTile({super.key, required this.chat});

  final Chat chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return ListTile(
      key: const ValueKey('group-leave'),
      leading: Icon(Icons.logout_rounded, color: context.colors.error),
      title: Text(
        l10n.groupLeave,
        style: TextStyle(color: context.colors.error),
      ),
      onTap: () => _leave(context, ref),
    );
  }

  Future<void> _leave(BuildContext context, WidgetRef ref) async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = context.l10n.groupLeaveFailed;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(dialog.l10n.groupLeaveTitle(chat.title)),
        content: Text(dialog.l10n.groupLeaveBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(dialog.l10n.commonCancel),
          ),
          TextButton(
            key: const ValueKey('group-leave-confirm'),
            onPressed: () => Navigator.of(dialog).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialog).colorScheme.error,
            ),
            child: Text(dialog.l10n.groupLeaveConfirm),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final selected = ref.read(selectedChatProvider.notifier);
    final wasSelected = ref.read(selectedChatProvider) == chat.id;
    try {
      await ref.read(chatRepositoryProvider).deleteChat(chat.id);
    } on Object catch (error) {
      debugPrint('weft: leaving a group failed: ${error.runtimeType}');
      messenger?.showSnackBar(SnackBar(content: Text(failed)));
      return;
    }
    if (wasSelected) selected.select(null);
    navigator.popUntil((route) => route.isFirst);
  }
}
