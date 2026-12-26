import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/intents.dart' show SharedPayload;
import '../../app/localisation.dart';
import '../../app/providers.dart' show clockProvider;
import '../../app/share_opener.dart';
import '../../app/todo_order_providers.dart';
import '../../app/todo_providers.dart';
import '../../services/todo/todo_message.dart';
import '../../services/todo/todo_order.dart';

/// Shares the to-do [id], and more if the user ticks them: shows the message
/// word for word, then sends it to a chat or hands it to another app.
///
/// Nothing leaves before the user picks where it goes.
Future<void> showTodoShareSheet(BuildContext context, String id) =>
    showWeftPanel<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => TodoShareSheet(id: id),
    );

/// Hands text to the system's share sheet; whether the user picked an app.
typedef TodoSystemShare = Future<bool> Function(String text, Rect? origin);

/// The system's share sheet, or null where there is none worth opening: on
/// Linux it would write an e-mail, and a browser may have none.
final todoSystemShareProvider = Provider<TodoSystemShare?>((ref) {
  if (kIsWeb || defaultTargetPlatform == TargetPlatform.linux) return null;
  return (text, origin) async {
    final result = await SharePlus.instance.share(
      ShareParams(text: text, sharePositionOrigin: origin),
    );
    return result.status == ShareResultStatus.success;
  };
});

class TodoShareSheet extends ConsumerStatefulWidget {
  const TodoShareSheet({super.key, required this.id});

  /// The to-do it was opened from.
  final String id;

  @override
  ConsumerState<TodoShareSheet> createState() => _TodoShareSheetState();
}

class _TodoShareSheetState extends ConsumerState<TodoShareSheet> {
  /// How many to-dos are offered before "Show more".
  static const int _few = 5;

  late final Set<String> _chosen = {widget.id};
  final _otherApp = GlobalKey();
  bool _adding = false;
  bool _all = false;

  /// Holds still under the boxes that are being ticked, like the list does.
  TodoArrangement? _standing;

  Future<void> _toChat(String text) async {
    final navigator = Navigator.of(context);
    final sent = await ref.read(shareOpenerProvider)(
      context,
      SharedPayload(text: text, formatted: todoMessageFormatted(text)),
    );
    if (sent && mounted) navigator.pop();
  }

  Future<void> _toOtherApp(TodoSystemShare share, String text) async {
    final navigator = Navigator.of(context);
    final box = _otherApp.currentContext?.findRenderObject() as RenderBox?;
    final shared = await share(
      text,
      box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    );
    if (shared && mounted) navigator.pop();
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showWeftMessage(context, context.l10n.chatCopiedToClipboard);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final now = ref.watch(clockProvider)();
    final items = ref.watch(todoListProvider);
    final sorted = ref.watch(
      todosInOrderProvider(
        ref.watch(todoPreferencesProvider.select((p) => p.order)),
      ),
    );
    final standing = (_standing ?? TodoArrangement.of(sorted)).settle(sorted);
    _standing = standing;
    // The one it was opened from first, then the open ones as listed.
    final offered = [
      for (final item in items)
        if (item.id == widget.id) item,
      for (final (:item, section: _) in standing.show(sorted))
        if (item.id != widget.id) item,
    ];
    final chosen = [
      for (final item in offered)
        if (_chosen.contains(item.id)) item,
    ];
    final text = todoMessageText(
      chosen,
      heading: l10n.todoSendHeading,
      withDue: l10n.todoSendDue,
      locale: Localizations.localeOf(context).toLanguageTag(),
      now: now,
    );
    final systemShare = ref.watch(todoSystemShareProvider);
    final quiet = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );

    final toChat = FilledButton.icon(
      key: const ValueKey('todo-share-chat'),
      icon: const Icon(Icons.chat_bubble_outline_rounded),
      label: Text(l10n.todoSendChooseChat),
      onPressed: text.isEmpty ? null : () => _toChat(text),
    );
    final elsewhere = systemShare != null
        ? OutlinedButton.icon(
            key: _otherApp,
            icon: const Icon(Icons.ios_share_rounded),
            label: Text(l10n.todoSendOtherApp),
            onPressed: text.isEmpty
                ? null
                : () => _toOtherApp(systemShare, text),
          )
        : OutlinedButton.icon(
            icon: const Icon(Icons.copy_rounded),
            label: Text(l10n.commonCopy),
            onPressed: text.isEmpty ? null : () => _copy(text),
          );

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Stays while the to-dos under it scroll.
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              WeftSpace.xl,
              context.isMac ? WeftSpace.lg : 0,
              WeftSpace.xl,
              WeftSpace.md,
            ),
            child: Text(
              l10n.todoSendTitle,
              style: context.text.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.xl,
                0,
                WeftSpace.xl,
                WeftSpace.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (text.isNotEmpty)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Container(
                        key: const ValueKey('todo-share-preview'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: WeftSpace.md,
                          vertical: WeftSpace.sm,
                        ),
                        decoration: BoxDecoration(
                          color: palette.ownBubble,
                          borderRadius: WeftRadius.allLg,
                        ),
                        child: Text(
                          text,
                          style: context.text.bodyLarge?.copyWith(
                            color: palette.ownBubbleText,
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(height: WeftSpace.sm),
                  Text(l10n.todoSendOnlyThis, style: quiet),
                  // Its words come from a chat, and can name somebody.
                  if (chosen.any((item) => item.fromAi)) ...[
                    const SizedBox(height: WeftSpace.sm),
                    Row(
                      key: const ValueKey('todo-share-from-chat'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.auto_awesome_outlined,
                          size: 18,
                          color: context.colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: WeftSpace.sm),
                        Expanded(
                          child: Text(l10n.todoSendFromChat, style: quiet),
                        ),
                      ],
                    ),
                  ],
                  if (offered.length > 1) ...[
                    const SizedBox(height: WeftSpace.sm),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: const ValueKey('todo-share-add'),
                        icon: Icon(
                          _adding
                              ? Icons.expand_less_rounded
                              : Icons.add_rounded,
                        ),
                        label: Text(l10n.todoSendMore),
                        onPressed: () => setState(() => _adding = !_adding),
                      ),
                    ),
                    if (_adding) ...[
                      for (final item in _all ? offered : offered.take(_few))
                        CheckboxListTile(
                          key: ValueKey('todo-share-${item.id}'),
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(item.title),
                          value: _chosen.contains(item.id),
                          onChanged: (on) => setState(
                            () => on ?? false
                                ? _chosen.add(item.id)
                                : _chosen.remove(item.id),
                          ),
                        ),
                      if (!_all && offered.length > _few)
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton(
                            key: const ValueKey('todo-share-all'),
                            onPressed: () => setState(() => _all = true),
                            child: Text(
                              l10n.todoSendShowMore(offered.length - _few),
                            ),
                          ),
                        ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.xl,
              WeftSpace.sm,
              WeftSpace.xl,
              WeftSpace.lg,
            ),
            // A sheet has them across its width. A Mac dialog has the main one
            // at its end, as wide as its words, like every other dialog there.
            child: context.isMac
                ? OverflowBar(
                    alignment: MainAxisAlignment.end,
                    overflowAlignment: OverflowBarAlignment.end,
                    spacing: WeftSpace.sm,
                    overflowSpacing: WeftSpace.sm,
                    children: [elsewhere, toChat],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      toChat,
                      const SizedBox(height: WeftSpace.sm),
                      elsewhere,
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
