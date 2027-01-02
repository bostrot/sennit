import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../app/intents.dart';
import '../../app/localisation.dart';
import '../settings/settings_section.dart';
import 'sticker_image.dart';
import 'sticker_picker.dart' show stickerPackName;
import 'sticker_providers.dart';

/// Settings ▸ Stickers: the user's packs in their order, renamed and removed
/// here; the packs their rooms offer; and adding a room's packs by link.
///
/// Every change goes to account data, so the user's other devices — and
/// other Matrix clients — see the same packs in the same order.
class StickersScreen extends ConsumerStatefulWidget {
  const StickersScreen({super.key});

  @override
  ConsumerState<StickersScreen> createState() => _StickersScreenState();
}

class _StickersScreenState extends ConsumerState<StickersScreen> {
  /// The order just dragged into place, shown until the write comes back.
  List<StickerPack>? _dragged;

  Future<void> _run(Future<void> Function() action, {String? done}) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l10n = context.l10n;
    try {
      await action();
      if (done != null) {
        messenger?.showSnackBar(SnackBar(content: Text(done)));
      }
    } on Object catch (error) {
      debugPrint('weft: sticker packs: $error');
      messenger?.showSnackBar(
        SnackBar(content: Text(l10n.stickersChangeFailed)),
      );
    } finally {
      if (mounted) setState(() => _dragged = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final packs = ref.watch(stickerPacksProvider);
    ref.watch(stickerPacksRevisionProvider);
    final mine = _dragged ?? packs?.packs() ?? const <StickerPack>[];
    final offered = packs?.offeredElsewhere() ?? const <StickerPack>[];

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(l10n.settingsStickersTitle),
        actions: [
          if (packs != null)
            IconButton(
              tooltip: l10n.stickersAddFromLink,
              icon: const Icon(Icons.add_link_rounded),
              onPressed: () => _addFromLink(packs),
            ),
        ],
      ),
      body: WeftReadingPane(
        child: ReorderableListView.builder(
          padding: const EdgeInsets.all(WeftSpace.lg),
          buildDefaultDragHandles: false,
          header: Padding(
            padding: const EdgeInsets.only(bottom: WeftSpace.sm),
            child: SettingsSectionHeader(
              title: l10n.stickersYourPacks,
              subtitle: mine.isEmpty
                  ? l10n.stickersEmptyBody
                  : l10n.stickersYourPacksSubtitle,
            ),
          ),
          footer: offered.isEmpty || packs == null
              ? null
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Divider(height: WeftSpace.xl),
                    SettingsSectionHeader(
                      title: l10n.stickersOffered,
                      subtitle: l10n.stickersOfferedSubtitle,
                    ),
                    for (final pack in offered)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: StickerImage(pack.coverUrl, size: 40),
                        title: Text(stickerPackName(context, pack)),
                        subtitle: Text(
                          l10n.stickersCount(pack.stickers.length),
                        ),
                        trailing: TextButton(
                          onPressed: () => _run(
                            () => packs.addPack(pack),
                            done: l10n.stickersPackAdded,
                          ),
                          child: Text(l10n.commonAdd),
                        ),
                      ),
                  ],
                ),
          itemCount: mine.length,
          onReorderItem: (from, to) {
            if (packs == null) return;
            final reordered = [...mine];
            reordered.insert(to, reordered.removeAt(from));
            setState(() => _dragged = reordered);
            _run(() => packs.reorder([for (final p in reordered) p.id]));
          },
          itemBuilder: (context, i) {
            final pack = mine[i];
            return ListTile(
              key: ValueKey(pack.id),
              contentPadding: EdgeInsets.zero,
              leading: StickerImage(pack.coverUrl, size: 40),
              title: Text(stickerPackName(context, pack)),
              subtitle: Text(l10n.stickersCount(pack.stickers.length)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  WeftMenuButton<_PackAction>(
                    tooltip: l10n.commonMore,
                    onSelected: (action) => switch (action) {
                      _PackAction.rename => _rename(packs!, pack),
                      _PackAction.remove => _remove(packs!, pack),
                    },
                    groups: (_) => [
                      [
                        WeftMenuEntry(
                          value: _PackAction.rename,
                          icon: Icons.edit_outlined,
                          label: l10n.stickersRename,
                        ),
                        WeftMenuEntry(
                          value: _PackAction.remove,
                          icon: Icons.delete_outline_rounded,
                          label: l10n.stickersRemove,
                          destructive: true,
                        ),
                      ],
                    ],
                  ),
                  ReorderableDragStartListener(
                    index: i,
                    child: Tooltip(
                      message: l10n.stickersReorder,
                      child: const WeftTapTarget(
                        child: Icon(Icons.drag_handle_rounded),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _rename(StickerPacks packs, StickerPack pack) async {
    final initial = stickerPackName(context, pack);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _RenameDialog(initial: initial),
    );
    if (name == null || name.trim() == initial || !mounted) return;
    await _run(() => packs.renamePack(pack, name));
  }

  Future<void> _remove(StickerPacks packs, StickerPack pack) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.stickersRemoveTitle(stickerPackName(context, pack))),
        content: Text(
          pack.isPersonal
              ? l10n.stickersRemovePersonalBody
              : l10n.stickersRemoveBody,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(l10n.stickersRemove),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() => packs.removePack(pack));
  }

  Future<void> _addFromLink(StickerPacks packs) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final link = await showDialog<OpenRoomLink>(
      context: context,
      builder: (_) => const _AddFromLinkDialog(),
    );
    if (link == null || !mounted) return;
    try {
      final added = await packs.addPacksFromRoom(
        link.roomIdOrAlias,
        via: link.via,
      );
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            added == 0
                ? l10n.stickersLinkNoPacks
                : l10n.stickersPacksAdded(added),
          ),
        ),
      );
    } on Object catch (error) {
      debugPrint('weft: adding packs from ${link.roomIdOrAlias}: $error');
      messenger?.showSnackBar(SnackBar(content: Text(l10n.stickersLinkFailed)));
    }
  }
}

enum _PackAction { rename, remove }

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});

  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.stickersRenameTitle),
      content: TextField(
        controller: _name,
        textCapitalization: TextCapitalization.sentences,
        inputFormatters: const [TabMovesFocusFormatter()],
        autofocus: true,
        decoration: InputDecoration(labelText: l10n.stickersPackName),
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_name.text),
          child: Text(l10n.commonSave),
        ),
      ],
    );
  }
}

/// The room a pack link names: a matrix.to or `matrix:` link, or a bare
/// `#alias:server` or `!id:server`.
OpenRoomLink? stickerPackLink(String input) {
  final text = input.trim();
  if (RegExp(r'^[#!][^\s:]+:\S+$').hasMatch(text)) return OpenRoomLink(text);
  return OpenRoomLink.tryParse(text);
}

class _AddFromLinkDialog extends StatefulWidget {
  const _AddFromLinkDialog();

  @override
  State<_AddFromLinkDialog> createState() => _AddFromLinkDialogState();
}

class _AddFromLinkDialogState extends State<_AddFromLinkDialog> {
  final _link = TextEditingController();
  bool _invalid = false;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  void _submit() {
    final link = stickerPackLink(_link.text);
    if (link == null) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.of(context).pop(link);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.stickersAddFromLink),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.stickersAddFromLinkBody),
          const SizedBox(height: WeftSpace.md),
          TextField(
            controller: _link,
            inputFormatters: const [TabMovesFocusFormatter()],
            autofocus: true,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: l10n.stickersLinkLabel,
              errorText: _invalid ? l10n.stickersLinkInvalid : null,
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
        TextButton(onPressed: _submit, child: Text(l10n.commonAdd)),
      ],
    );
  }
}

/// The packs [roomId] offers, each with Add — what "Add sticker pack" on a
/// received sticker opens.
Future<void> showRoomStickerPacksSheet(BuildContext context, String roomId) =>
    showWeftPanel<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _RoomPacksSheet(roomId: roomId),
    );

class _RoomPacksSheet extends ConsumerWidget {
  const _RoomPacksSheet({required this.roomId});

  final String roomId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    ref.watch(stickerPacksRevisionProvider);
    final packs = ref.watch(stickerPacksProvider);
    final offered = packs?.offeredBy(roomId) ?? const <StickerPack>[];
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
            child: Semantics(
              header: true,
              child: Text(
                l10n.stickersInThisChat,
                style: context.text.titleMedium,
              ),
            ),
          ),
          for (final pack in offered)
            ListTile(
              leading: StickerImage(pack.coverUrl, size: 40),
              title: Text(stickerPackName(context, pack)),
              subtitle: Text(l10n.stickersCount(pack.stickers.length)),
              trailing: pack.enabled
                  ? Text(l10n.stickersPackAdded)
                  : TextButton(
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.maybeOf(context);
                        try {
                          await packs!.addPack(pack);
                        } on Object catch (error) {
                          debugPrint('weft: adding ${pack.id}: $error');
                          messenger?.showSnackBar(
                            SnackBar(content: Text(l10n.stickersChangeFailed)),
                          );
                        }
                      },
                      child: Text(l10n.commonAdd),
                    ),
            ),
          const SizedBox(height: WeftSpace.md),
        ],
      ),
    );
  }
}
