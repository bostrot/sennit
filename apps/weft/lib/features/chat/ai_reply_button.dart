import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/reply_draft_providers.dart' show AiComposerState;
import '../../services/ai/reply_draft.dart';
import '../call/call_labels.dart' show formatCallDuration;
import 'composer_shell.dart';

/// The composer's AI button: a tap writes a reply draft into the field,
/// a long press or a right click offers the rewrites.
///
/// Drawn in every state but [AiComposerState.hidden], so the feature can be
/// found: badged with a lock where Pro is needed, dimmed where no model is
/// set up — each still answers a tap, with the Pro screen or with where to
/// add one. While a draft is written it is a spinner, and a tap on it
/// cancels.
class AiReplyButton extends StatelessWidget {
  const AiReplyButton({
    super.key,
    required this.state,
    required this.busy,
    required this.hasText,
    required this.onWrite,
    required this.onCancel,
    this.compact = false,
  });

  final AiComposerState state;

  /// Whether a draft is being written right now.
  final bool busy;

  /// Whether the field has text the rewrites can work on.
  final bool hasText;

  /// Asked for a draft in [ReplyDraftMode]; also what a tap does in the
  /// locked and no-model states, where the chat view explains instead.
  final ValueChanged<ReplyDraftMode> onWrite;
  final VoidCallback onCancel;

  /// The Mac's smaller controls.
  final bool compact;

  static String modeLabel(AppL10n l10n, ReplyDraftMode mode) => switch (mode) {
    ReplyDraftMode.reply => l10n.aiReplyMenuWrite,
    ReplyDraftMode.shorter => l10n.aiReplyMenuShorter,
    ReplyDraftMode.friendlier => l10n.aiReplyMenuFriendlier,
    ReplyDraftMode.formal => l10n.aiReplyMenuFormal,
    ReplyDraftMode.fixGrammar => l10n.aiReplyMenuFixGrammar,
  };

  static IconData _modeIcon(ReplyDraftMode mode) => switch (mode) {
    ReplyDraftMode.reply => Icons.auto_awesome_rounded,
    ReplyDraftMode.shorter => Icons.short_text_rounded,
    ReplyDraftMode.friendlier => Icons.sentiment_satisfied_alt_rounded,
    ReplyDraftMode.formal => Icons.business_center_outlined,
    ReplyDraftMode.fixGrammar => Icons.spellcheck_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final ready = state == AiComposerState.ready;

    if (busy) {
      return IconButton(
        key: const ValueKey('ai-reply-cancel'),
        tooltip: l10n.aiReplyCancelTooltip,
        iconSize: compact ? 17 : null,
        visualDensity: compact ? VisualDensity.compact : null,
        constraints: compact
            ? const BoxConstraints.tightFor(width: 28, height: 28)
            : null,
        padding: compact ? EdgeInsets.zero : null,
        onPressed: onCancel,
        icon: SizedBox.square(
          dimension: compact ? 14 : 18,
          child: const CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    Widget icon = Icon(
      Icons.auto_awesome_rounded,
      color: ready ? context.colors.primary : context.colors.onSurfaceVariant,
    );
    if (state == AiComposerState.locked) {
      icon = Badge(
        backgroundColor: context.colors.surfaceContainerHighest,
        label: Icon(
          Icons.lock_rounded,
          size: 9,
          color: context.colors.onSurfaceVariant,
        ),
        child: icon,
      );
    }

    return MenuAnchor(
      menuChildren: [
        for (final mode in ReplyDraftMode.values)
          MenuItemButton(
            leadingIcon: Icon(_modeIcon(mode), size: 18),
            // A rewrite needs something to rewrite.
            onPressed: mode == ReplyDraftMode.reply || hasText
                ? () => onWrite(mode)
                : null,
            child: Text(modeLabel(l10n, mode)),
          ),
      ],
      builder: (context, menu, _) {
        void openMenu() {
          if (!ready) return onWrite(ReplyDraftMode.reply);
          unawaited(HapticFeedback.selectionClick());
          menu.isOpen ? menu.close() : menu.open();
        }

        // The tooltip shows on hover only: a `Tooltip` claims long presses
        // by default, and the long press here is the menu's.
        final name = switch (state) {
          AiComposerState.noProvider => l10n.aiReplySetUpTooltip,
          _ => l10n.aiReplyTooltip,
        };
        return Tooltip(
          message: name,
          // It would name whatever is around the button, not the button.
          excludeFromSemantics: true,
          triggerMode: TooltipTriggerMode.manual,
          child: GestureDetector(
            onLongPress: openMenu,
            onSecondaryTap: openMenu,
            child: IconButton(
              key: const ValueKey('ai-reply-button'),
              iconSize: compact ? 17 : null,
              visualDensity: compact ? VisualDensity.compact : null,
              constraints: compact
                  ? const BoxConstraints.tightFor(width: 28, height: 28)
                  : null,
              padding: compact ? EdgeInsets.zero : null,
              onPressed: () => onWrite(ReplyDraftMode.reply),
              icon: Semantics(label: name, child: icon),
            ),
          ),
        );
      },
    );
  }
}

/// One to three suggested replies above the composer; a tap puts one into
/// the field, unsent.
class AiReplyChips extends StatelessWidget {
  const AiReplyChips({
    super.key,
    required this.suggestions,
    required this.onPick,
    required this.onDismiss,
    this.onDraft,
  });

  final List<String> suggestions;
  final ValueChanged<String> onPick;
  final VoidCallback onDismiss;

  /// Writes a longer reply into the field, as the composer's AI button does.
  /// Null where that is not set up.
  final VoidCallback? onDraft;

  /// Pills with an edge in the ink of the page, for a design that wants them.
  Widget _pill(
    BuildContext context, {
    required String label,
    required VoidCallback onPressed,
    IconData? icon,
    String? tooltip,
  }) {
    final ink = context.colors.onSurface;
    return ActionChip(
      avatar: icon == null ? null : Icon(icon, size: 16, color: ink),
      label: Text(label),
      tooltip: tooltip,
      labelStyle: context.text.labelLarge?.copyWith(
        color: ink,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
      backgroundColor: context.colors.surface,
      shape: const StadiumBorder(),
      side: BorderSide(color: ink),
      materialTapTargetSize: MaterialTapTargetSize.padded,
      onPressed: onPressed,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final outlined = context.design.replies.outlined;
    return Semantics(
      container: true,
      label: l10n.aiReplySuggestionsLabel,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          start: WeftSpace.md,
          end: WeftSpace.xs,
          top: WeftSpace.xs,
        ),
        child: Row(
          children: [
            if (!outlined) ...[
              Icon(
                Icons.auto_awesome_rounded,
                size: 16,
                color: context.colors.primary,
              ),
              const SizedBox(width: WeftSpace.sm),
            ],
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final reply in suggestions.take(3))
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          end: WeftSpace.sm,
                        ),
                        child: outlined
                            ? _pill(
                                context,
                                label: reply,
                                onPressed: () => onPick(reply),
                              )
                            : ActionChip(
                                label: Text(reply),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => onPick(reply),
                              ),
                      ),
                    if (onDraft case final onDraft? when outlined)
                      _pill(
                        context,
                        icon: Icons.auto_awesome_rounded,
                        label: l10n.aiReplyDraftPill,
                        tooltip: l10n.aiReplyTooltip,
                        onPressed: onDraft,
                      ),
                  ],
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded, size: 18),
              tooltip: l10n.commonClose,
              visualDensity: outlined ? null : VisualDensity.compact,
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}

/// The strip above the composer while a reply draft is written, and after:
/// what is happening, how long it has taken, and Cancel — then Undo, which
/// puts back what the field held before, and Regenerate.
///
/// A live region, as the quick message bar is, so a screen reader hears
/// "Writing a reply…" and then "check it, then send"; the running count is
/// left out of it.
class AiDraftBar extends StatefulWidget {
  const AiDraftBar({
    super.key,
    required this.busy,
    required this.onCancel,
    required this.onRegenerate,
    this.onUndo,
  });

  final bool busy;
  final VoidCallback onCancel;
  final VoidCallback onRegenerate;

  /// Puts back what was in the field before; null when nothing was.
  final VoidCallback? onUndo;

  @override
  State<AiDraftBar> createState() => _AiDraftBarState();
}

class _AiDraftBarState extends State<AiDraftBar> {
  /// How long a wait goes before the bar starts counting it.
  static const _countAfter = Duration(seconds: 5);

  final _waited = Stopwatch();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(AiDraftBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.busy != widget.busy) _follow();
  }

  void _follow() {
    _tick?.cancel();
    _tick = null;
    _waited
      ..stop()
      ..reset();
    if (!widget.busy) return;
    _waited.start();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_waited.elapsed >= _countAfter) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final busy = widget.busy;
    final waited = _waited.elapsed;
    return ComposerStrip(
      color: context.colors.surfaceContainerHigh,
      padding: const EdgeInsetsDirectional.only(
        start: WeftSpace.lg,
        end: WeftSpace.xs,
      ),
      child: Row(
        children: [
          if (busy)
            const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(
              Icons.auto_awesome_rounded,
              size: 16,
              color: context.colors.primary,
            ),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                busy ? l10n.aiReplyWriting : l10n.aiReplyWritten,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.text.bodySmall,
              ),
            ),
          ),
          if (busy && waited >= _countAfter)
            ExcludeSemantics(
              child: Text(
                formatCallDuration(waited)!,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          if (busy)
            TextButton(
              onPressed: widget.onCancel,
              child: Text(l10n.commonCancel),
            )
          else ...[
            if (widget.onUndo != null)
              TextButton(
                onPressed: widget.onUndo,
                child: Text(l10n.aiReplyUndo),
              ),
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 18),
              tooltip: l10n.quickMessageRegenerate,
              visualDensity: VisualDensity.compact,
              onPressed: widget.onRegenerate,
            ),
            IconButton(
              icon: const Icon(Icons.close_rounded, size: 18),
              tooltip: l10n.commonClose,
              visualDensity: VisualDensity.compact,
              onPressed: widget.onCancel,
            ),
          ],
        ],
      ),
    );
  }
}
