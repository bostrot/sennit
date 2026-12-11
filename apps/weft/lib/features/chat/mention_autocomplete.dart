import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import 'mention_suggestions.dart';

const double _popupWidth = 280;

/// `@` in a group's composer offers to mention everyone, as `@room`.
///
/// Wraps the composer's field the way [EmojiShortcodeAutocomplete] does and
/// takes keys the same way: while the suggestion is showing, Return or Tab
/// puts `@room` in place of the `@query` and Escape closes it; otherwise
/// every key goes on to the field untouched. A tap on the row works on a
/// phone too, where there is no Return to press.
///
/// Off with [enabled] false — a conversation with one person, or a group
/// whose power levels do not let the user notify the room, where an `@room`
/// would ping nobody and the entry would only promise that it does.
class MentionAutocomplete extends StatefulWidget {
  const MentionAutocomplete({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.child,
    this.enabled = true,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool enabled;
  final Widget child;

  @override
  State<MentionAutocomplete> createState() => _MentionAutocompleteState();
}

class _MentionAutocompleteState extends State<MentionAutocomplete> {
  final _portal = OverlayPortalController();
  final _link = LayerLink();

  MentionQuery? _query;

  /// Where the `@` was when Escape closed the suggestion. It stays closed for
  /// that `@query` however much more is typed, and opens again for the next.
  int? _dismissedAt;

  bool get _open => _query != null;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
    widget.focusNode.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(MentionAutocomplete old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onText);
      widget.controller.addListener(_onText);
    }
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_onFocus);
      widget.focusNode.addListener(_onFocus);
    }
    if (!widget.enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    widget.focusNode.removeListener(_onFocus);
    super.dispose();
  }

  void _onFocus() {
    if (!widget.focusNode.hasFocus) _close();
  }

  void _onText() {
    if (!widget.enabled) return;
    final query = mentionQueryAt(widget.controller.value);
    if (query == null || query.start == _dismissedAt) {
      if (query == null) _dismissedAt = null;
      _close();
      return;
    }
    final l10n = context.l10n;
    if (!matchesEveryone(query.text, label: l10n.mentionEveryone)) {
      _close();
      return;
    }
    if (query == _query) return;
    final opening = _query == null;
    setState(() => _query = query);
    _portal.show();
    if (opening) announce(context, l10n.mentionEveryoneAnnouncement);
  }

  void _close() {
    if (_query == null) return;
    if (mounted) setState(() => _query = null);
    _portal.hide();
  }

  void _insert() {
    final query = _query;
    if (query == null) return;
    _close();
    widget.controller.value = insertRoomMention(widget.controller.value, query);
    widget.focusNode.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_open || event is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final plain =
        !keys.isShiftPressed &&
        !keys.isControlPressed &&
        !keys.isMetaPressed &&
        !keys.isAltPressed;
    final key = event.logicalKey;
    if (plain &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.tab)) {
      if (event is KeyDownEvent) _insert();
    } else if (key == LogicalKeyboardKey.escape) {
      _dismissedAt = _query?.start;
      _close();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: _buildPopup,
          child: widget.child,
        ),
      ),
    );
  }

  Widget _buildPopup(BuildContext overlayContext) {
    if (!_open) return const SizedBox.shrink();
    final box = context.findRenderObject();
    final width = box is RenderBox && box.hasSize
        ? box.size.width
        : _popupWidth;
    final popupWidth = width < _popupWidth ? width : _popupWidth;
    // The direction of what is being typed rather than of the app: Arabic in
    // an English UI puts the caret on the right and the list has to open from
    // there, towards the words.
    final rtl =
        (textDirectionOf(widget.controller.text) ??
            Directionality.of(context)) ==
        TextDirection.rtl;
    final colors = context.colors;
    final l10n = context.l10n;

    return CompositedTransformFollower(
      link: _link,
      targetAnchor: rtl ? Alignment.topRight : Alignment.topLeft,
      followerAnchor: rtl ? Alignment.bottomRight : Alignment.bottomLeft,
      offset: const Offset(0, -WeftSpace.xs),
      child: Align(
        alignment: rtl ? Alignment.bottomRight : Alignment.bottomLeft,
        child: TextFieldTapRegion(
          child: SizedBox(
            width: popupWidth,
            child: Semantics(
              container: true,
              label: l10n.mentionSuggestionsLabel,
              explicitChildNodes: true,
              child: Material(
                color: colors.surfaceContainerHigh,
                elevation: 6,
                borderRadius: WeftRadius.allSm,
                clipBehavior: Clip.antiAlias,
                child: Semantics(
                  button: true,
                  selected: true,
                  child: InkWell(
                    // Never focusable: focus stays in the composer.
                    canRequestFocus: false,
                    onTap: _insert,
                    child: Container(
                      color: colors.secondaryContainer,
                      padding: const EdgeInsets.symmetric(
                        horizontal: WeftSpace.md,
                        vertical: WeftSpace.sm,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.groups_outlined,
                            size: 20,
                            color: colors.onSecondaryContainer,
                          ),
                          const SizedBox(width: WeftSpace.sm),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  l10n.mentionEveryone,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.text.bodyMedium?.copyWith(
                                    color: colors.onSecondaryContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  l10n.mentionEveryoneHint,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.text.bodySmall?.copyWith(
                                    color: colors.onSecondaryContainer,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: WeftSpace.sm),
                          Text(
                            kRoomMention,
                            textDirection: TextDirection.ltr,
                            style: context.text.bodySmall?.copyWith(
                              color: colors.onSecondaryContainer,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
