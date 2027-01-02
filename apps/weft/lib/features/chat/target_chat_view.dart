import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/chat_target.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/shortcuts.dart';
import 'chat_bar.dart';
import 'chat_body.dart';
import 'chat_composer.dart';
import 'chat_thread.dart';
import 'emoji_picker_sheet.dart';
import 'message_actions_sheet.dart';
import 'message_bubble.dart';

/// What a message of a [ChatTarget] can do. The rest of the menu — react,
/// forward, save, remind, translate, hide — goes to a network, to another
/// chat or through the user's chat history, and none of those is here.
const Set<MessageAction> _targetActions = {
  MessageAction.reply,
  MessageAction.copy,
  MessageAction.selectText,
  MessageAction.delete,
};

/// A conversation with a [ChatTarget]: the bar, timeline, bubbles, composer
/// and keys of a normal chat, over messages that are in no room.
class TargetChatView extends ConsumerStatefulWidget {
  const TargetChatView({super.key, required this.target});

  final ChatTarget target;

  @override
  ConsumerState<TargetChatView> createState() => _TargetChatViewState();
}

class _TargetChatViewState extends ConsumerState<TargetChatView>
    with ChatThread<TargetChatView> {
  late final ComposerHandle _composerHandle;
  late final LatestMessageHandle _latestHandle;
  Timer? _draftSave;

  ChatTarget get _target => widget.target;

  bool get _canSend => _target.insteadOfComposer == null;

  @override
  void initState() {
    super.initState();
    if (_target.draft.isNotEmpty) {
      composer.value = TextEditingValue(
        text: _target.draft,
        selection: TextSelection.collapsed(offset: _target.draft.length),
      );
    }
    composer.addListener(_onComposerChanged);
    _composerHandle = ref.read(composerHandleProvider)
      // Without a chat id: "this chat" in a shortcut means one on a network.
      ..register(this, composerFocus);
    _latestHandle = ref.read(latestMessageHandleProvider)
      ..register(this, isAway: () => awayFromLatest.value, jump: jumpToLatest);
  }

  @override
  void didUpdateWidget(TargetChatView old) {
    super.didUpdateWidget(old);
    // Answering a message that has been deleted, or with nothing to send.
    final answering = composerContext?.message.eventId;
    if (answering != null &&
        (!_canSend || !loadedMessages.any((m) => m.eventId == answering))) {
      composerContext = null;
    }
  }

  @override
  void dispose() {
    if (_draftSave?.isActive ?? false) _saveDraft();
    _composerHandle.release(this);
    _latestHandle.release(this);
    super.dispose();
  }

  void _onComposerChanged() {
    _draftSave?.cancel();
    _draftSave = Timer(const Duration(seconds: 1), _saveDraft);
  }

  void _saveDraft() {
    _draftSave?.cancel();
    _target.saveDraft?.call(composer.text);
  }

  // ---- ChatThread -----------------------------------------------------------

  @override
  List<WeftMessage> get loadedMessages => _target.messages;

  @override
  bool get useRootNavigator => !_target.panelsInside;

  @override
  Object? get threadIdentity => _target.id;

  @override
  void enterComposerContext(ComposerContext context) {
    if (!_canSend || _isRow(context.message)) return;
    setState(() => composerContext = context);
    composerFocus.requestFocus();
  }

  @override
  void cancelComposerContext() => setState(() => composerContext = null);

  @override
  bool canDelete(WeftMessage message) =>
      _target.canDelete?.call(message.eventId) ?? false;

  @override
  Future<void> deleteMessage(WeftMessage message) async {
    final target = _target;
    if (!await confirmRedaction(context, body: target.deleteBody)) return;
    target.onDelete?.call(message.eventId);
  }

  // ---- this conversation ----------------------------------------------------

  /// Whether [message] is drawn by the target rather than as a bubble.
  bool _isRow(WeftMessage message) =>
      _target.rowBuilder?.call(context, message.eventId) != null;

  void _send() {
    final text = composer.text.trim();
    if (text.isEmpty) return;
    final replyTo = composerContext?.message.eventId;
    composer.clear();
    _saveDraft();
    if (composerContext != null) cancelComposerContext();
    // Down to the newest message, where the answer is being written.
    if (threadScroll.hasClients) threadScroll.jumpTo(0);
    _target.onSend(text, replyTo: replyTo);
  }

  Future<void> _openPicker(BuildContext anchor) async {
    final emoji = await showEmojiPickerSheet(
      context,
      anchorContext: anchor,
      useRootNavigator: useRootNavigator,
    );
    if (emoji != null && mounted) insertIntoComposer(emoji);
  }

  Future<void> _openActions(WeftMessage message, {Offset? at}) async {
    // Before the menu opens: it takes the focus, which clears the selection.
    final selected = threadSelection?.plainText.trim() ?? '';
    final only = {..._targetActions};
    if (!canDelete(message)) only.remove(MessageAction.delete);
    final choice = context.hasPointer && at != null
        ? await showDesktopMessageMenu(
            context,
            position: at,
            message: message,
            canReply: _canSend,
            only: only,
          )
        : await showMessageActionsSheet(
            context,
            message: message,
            canReply: _canSend,
            only: only,
            useRootNavigator: useRootNavigator,
          );
    if (choice == null || !mounted) return;
    switch (choice.action) {
      case MessageAction.reply:
        enterComposerContext(ComposerContext.reply(message));
      case MessageAction.copy:
        await copySelectionOr(message, selected: selected);
      case MessageAction.selectText:
        await selectText(message);
      case MessageAction.delete:
        await deleteMessage(message);
      // Not in [_targetActions], so never offered.
      default:
    }
  }

  ReplyPreview? _replyPreviewFor(WeftMessage message) {
    final id = message.replyToEventId;
    if (id == null) return null;
    final quoted = loadedMessages.where((m) => m.eventId == id).firstOrNull;
    // Deleted, or older than what is kept.
    if (quoted == null) return ReplyPreview.stub(id);
    return ReplyPreview(
      eventId: id,
      roomId: quoted.roomId,
      senderId: quoted.senderId,
      senderName: quoted.senderName,
      kind: quoted.kind,
      body: quoted.body,
      isOwn: quoted.isOwn,
    );
  }

  @override
  Widget build(BuildContext context) {
    final target = _target;
    final messages = target.messages;
    drawnMessages = messages;
    final rows = {for (final (i, m) in messages.indexed) m.eventId: i};
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      announceIncoming(_target.messages);
      countArrivals(_target.messages);
    });
    return Scaffold(
      backgroundColor: context.colors.surfaceContainerLowest,
      extendBodyBehindAppBar: true,
      appBar: searchOpen
          ? searchBar()
          : macSizedToolbar(context, _bar(context)),
      body: escapeCancels(
        child: FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: ChatBody(
            thread: FocusTraversalOrder(
              order: const NumericFocusOrder(1),
              child: messageList(
                indexOfKey: (id) {
                  final i = rows[id];
                  return i == null ? null : 1 + i;
                },
                itemCount: messages.length + 2,
                itemBuilder: (context, index) {
                  if (index == 0) return _foot();
                  if (index == messages.length + 1) {
                    return target.notice ?? const SizedBox.shrink();
                  }
                  return _row(context, index - 1);
                },
              ),
            ),
            below: [
              ?target.aboveComposer,
              FocusTraversalOrder(
                order: const NumericFocusOrder(2),
                child:
                    target.insteadOfComposer ??
                    ChatComposer(
                      controller: composer,
                      focusNode: composerFocus,
                      label: target.composerLabel,
                      composing: composerContext,
                      onCancelContext: cancelComposerContext,
                      onSend: _send,
                      onOpenPicker: (anchor) => unawaited(_openPicker(anchor)),
                      onPaste: () => unawaited(pasteText()),
                      sendOnEnter: ref.watch(sendOnEnterProvider),
                      sendWithReturn: ref.watch(sendWithReturnProvider),
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _bar(BuildContext context) {
    final mac = context.isMac;
    final target = _target;
    final style = mac
        ? context.text.titleSmall
        : context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700);
    return ChatBarShell(
      mac: mac,
      hasLeading: ModalRoute.of(context)?.impliesAppBarDismissal ?? false,
      avatar: target.avatar,
      name: Text(
        target.name,
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: (
        text: target.subtitle,
        color: context.colors.onSurfaceVariant,
        strong: false,
      ),
      openHint: target.openHint,
      onOpen: target.onOpen,
      actions: [
        ChatBarAction(
          mac: mac,
          icon: Icons.search_rounded,
          tooltip: context.l10n.chatSearch,
          onPressed: openSearch,
        ),
        for (final action in target.actions)
          ChatBarAction(
            mac: mac,
            icon: action.icon,
            tooltip: action.tooltip,
            onPressed: action.onPressed,
          ),
      ],
    );
  }

  /// The bottom of the list: the dots, and what the target puts under them.
  Widget _foot() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_target.typing case final label?)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: WeftTypingBubble(semanticsLabel: label),
        ),
      ?_target.belowNewest,
    ],
  );

  Widget _row(BuildContext context, int i) {
    final messages = _target.messages;
    final message = messages[i];
    final older = i + 1 < messages.length ? messages[i + 1] : null;
    final custom = _target.rowBuilder?.call(context, message.eventId);
    return WeftSelectionLine(
      key: ValueKey(message.eventId),
      child: Column(
        key: messageKeys.putIfAbsent(message.eventId, GlobalKey.new),
        children: [
          if (needsDayDivider(message, older))
            DayDivider(
              date: message.timestamp,
              onTap: () => unawaited(jumpToDate(message.timestamp)),
            ),
          if (_target.showNetworks &&
              NetworkChangeLine.belongs(context, message, older))
            NetworkChangeLine(network: message.network),
          custom ??
              SwipeToReply(
                enabled: _canSend,
                onReply: () =>
                    enterComposerContext(ComposerContext.reply(message)),
                child: MessageBubble(
                  message: message,
                  onDevice: true,
                  showNetwork: _target.showNetworks,
                  showSender: _target.isGroup,
                  previousAt: older?.timestamp,
                  senderAvatar: _target.isGroup ? null : _target.avatar,
                  // Nothing groups across a row that is no bubble.
                  groupedWithPrevious:
                      older != null &&
                      !_isRow(older) &&
                      groupsWith(message, older),
                  groupedWithNext:
                      i > 0 &&
                      !_isRow(messages[i - 1]) &&
                      !needsDayDivider(messages[i - 1], message) &&
                      groupsWith(messages[i - 1], message),
                  replyPreview: _replyPreviewFor(message),
                  highlighted: message.eventId == highlightEventId,
                  onActions: () => unawaited(_openActions(message)),
                  onActionsAt: (position) =>
                      unawaited(_openActions(message, at: position)),
                  onCopy: () => unawaited(copySelectionOr(message)),
                  onQuickReply: _canSend
                      ? () =>
                            enterComposerContext(ComposerContext.reply(message))
                      : null,
                  onDelete: canDelete(message)
                      ? () => unawaited(deleteMessage(message))
                      : null,
                  onHover: (inside) => hoverOn(message, inside: inside),
                  onJumpToReply: _jumpToReply,
                  onTapLink: _target.opensLinks ? openLink : null,
                ),
              ),
        ],
      ),
    );
  }

  /// Nothing to go to once the answered message has been deleted.
  void _jumpToReply(String id) {
    if (loadedMessages.any((m) => m.eventId == id)) showEvent(id);
  }
}
