import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/material.dart';
// `SelectionArea` reports what it holds as a `SelectedContent`, which lives in
// the rendering layer and is not re-exported by `material.dart`.
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_ai/weft_ai.dart' show AiFeature, kLlmMinTranscriptChars;
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_transcribe/weft_transcribe.dart'
    show TranscriptionNotSetUp, UnsupportedTranscriptionLanguage;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;
import 'package:weft_matrix/weft_matrix.dart'
    show
        RoomTrust,
        Sticker,
        bridgedCalendarInviteLine,
        bridgedCalendarTime,
        kBridgedCancelledMark,
        kBridgedReplyMarks;
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_richtext/weft_richtext.dart';
import 'package:weft_search/weft_search.dart';

import '../../app/merge_actions.dart';
import '../../app/chat_state_carrier.dart';
import '../../app/a11y.dart';
import '../../app/ai_features.dart';
import '../../app/auto_reply_providers.dart' show autoReplyEndpointProvider;
import '../../app/billing_providers.dart';
import '../../app/camera_photos.dart';
import '../../app/chat_mute.dart'
    show
        isChatMuted,
        mutedUntilLabel,
        policyMutedProvider,
        timedMuteEndProvider,
        unmuteChatEverywhere;
import '../../app/quick_message_providers.dart';
import '../../app/reply_draft_providers.dart';
import '../../app/draft_providers.dart';
import '../../app/intents.dart';
import '../../app/chat_topic_providers.dart';
import '../../app/hidden_messages.dart';
import '../../app/image_reader_providers.dart';
import '../../app/l10n_labels.dart';
import '../../app/home_assistant_providers.dart';
import '../../app/localisation.dart';
import '../../app/notification_providers.dart';
import '../../app/person_memory_providers.dart';
import '../../app/native_calendar_providers.dart';
import '../../app/open_in_messenger.dart';
import '../../app/providers.dart';
import '../../app/retention_providers.dart';
import '../../app/review_providers.dart';
import '../../app/now_providers.dart' show nowOpenQuestionProvider;
import '../../app/saved_messages.dart';
import '../../app/search_providers.dart';
import '../../app/secret_on_screen.dart';
import '../../app/share_providers.dart';
import '../../app/single_chat.dart';
import '../../app/shortcuts.dart';
import '../../app/sign_in_bot_chat.dart';
import '../../app/stores.dart';
import '../../app/waiting_separations.dart';
import '../../app/transcription_service.dart';
import '../../app/unverified_devices.dart';
import '../../app/usage_stats_providers.dart';
import '../../data/attachment_preparer.dart';
import '../../data/media_sender.dart';
import '../../data/chat_repository.dart';
import '../../data/first_sync.dart';
import '../../data/link_preview_sender.dart';
import '../../data/people_directory.dart';
import '../../data/read_points.dart';
import '../../data/thread_reader.dart';
import '../../services/now/chat_topics.dart' show kChatTopicsFrom;
import '../../services/account/account_deletion.dart' show ownUserIdProvider;
import '../../services/ai/event_title.dart'
    show messageWords, recentConversationTranscript;
import '../../services/ai/reply_chips_target.dart';
import '../../services/ai/translate_message.dart';
import '../../services/ai/conversation_context.dart' show kAiContextMessages;
import '../../services/ai/image_reading.dart' show ImageReader, kImageReadWait;
import '../../services/ai/quick_messages.dart';
import '../../services/ai/reply_draft.dart';
import '../../services/ai/reply_prompt.dart' show replyLanguage;
import '../../services/ai/voice_transcripts.dart' show heardMessages;
import '../../services/analytics/usage_stats.dart' show AiUsage;
import '../../services/attachments/attachment_picker.dart';
import '../../services/attachments/chat_prefetch.dart';
import '../../services/transcription/transcription_languages.dart';
import '../../services/billing/entitlements.dart';
import '../../services/attachments/media_windows.dart';
import '../../services/attachments/send_attachments.dart';
import '../../services/audio/voice_recorder.dart';
import '../../services/attachments/clipboard_images.dart';
import '../../services/links/link_preview_service.dart';
import '../../services/notifications/open_chats.dart';
import '../../app/message_scheduler.dart';
import '../../services/schedule/scheduled_actions.dart';
import '../../services/sms/sms_platform.dart' show SmsRefusal, SmsSendRefused;
import '../../services/status/status_feed.dart' show isStatusBroadcastChat;
import '../settings/contacts_access.dart' show SmsContactsBanner;
import '../settings/endpoints_screen.dart';
import '../settings/integrations_screen.dart';
import '../settings/models_screen.dart';
import '../settings/pro_screen.dart';
import '../settings/quick_messages_screen.dart';
import 'composer_link_preview.dart';
import 'composer_shell.dart';
import 'deleted_runs.dart';
import 'paperless_picker_sheet.dart';
import 'poll_card.dart';
import 'quick_message_sheet.dart';
import '../auth/verification_screen.dart';
import '../bridges/network_connection.dart';
import '../call/call_labels.dart' show formatCallDuration;
import '../call/chat_call_action.dart';
import 'chat_bar.dart';
import 'chat_bar_layout.dart';
import 'chat_body.dart';
import 'chat_composer.dart';
import 'chat_lens.dart';
import 'chat_thread.dart';
import 'chat_timeline.dart';
import 'message_bubble.dart';
import '../contact/block_flow.dart';
import '../inbox/inbox_shell.dart' show formatLastSeen;
import '../inbox/mute_sheet.dart' show chooseAndMute;
import '../contact/contact_profile.dart';
import '../share/share_target_sheet.dart';
import '../stickers/sticker_picker.dart';
import '../stickers/sticker_providers.dart';
import '../stickers/stickers_screen.dart' show showRoomStickerPacksSheet;
import '../../services/agenda/device_calendar.dart';
import '../../services/agenda/invite_calendar.dart';
import '../calendar/group_calendar.dart';
import 'ai_reply_button.dart';
import 'attachment_bubble.dart';
import 'attachment_preview_sheet.dart';
import 'attachment_source_sheet.dart';
import 'invite_time_picker.dart';
import 'edit_history_sheet.dart';
import 'emoji_picker_sheet.dart';
import 'history_footer.dart';
import 'jump_to_date.dart';
import 'jump_to_latest_button.dart';
import 'media_gallery.dart';
import 'media_viewer.dart';
import 'membership_lines.dart';
import 'message_actions_sheet.dart';
import 'message_link.dart';
import 'missing_media.dart';
import 'reaction_bar.dart';
import 'reply_network.dart';
import 'rich_text_view.dart';
import 'room_link.dart';
import 'translation_sheet.dart';
import 'unread_from.dart';
import 'voice_recording_bar.dart';
import 'network_disconnected_banner.dart';
import 'unverified_devices_banner.dart';

/// The name a conversation's route goes by, so the navigator can be asked
/// whether that conversation is already what is on screen.
String chatRouteName(String chatId) => 'chat:$chatId';

/// The route that shows one conversation full screen.
Route<void> chatRoute(String chatId, {String? eventId}) =>
    MaterialPageRoute<void>(
      settings: RouteSettings(name: chatRouteName(chatId)),
      builder: (_) => ChatView(chatId: chatId, initialEventId: eventId),
    );

/// Shows [chat] on its own, only to look at.
void openSingleChat(BuildContext context, SingleChat chat) => unawaited(
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ChatView(chatId: chat.roomId, preview: true, only: chat),
    ),
  ),
);

/// Opens [chatId] on [navigator] — unless it is already the screen on top.
///
/// Every door into a conversation used to push a new screen without looking:
/// a second tap on an inbox row before the first had finished animating, a
/// notification for the chat already open, a link to it. Each left another
/// copy of the same conversation on the stack, and Back then had to be
/// pressed once per copy before it went anywhere.
Future<void> pushChat(NavigatorState navigator, String chatId) {
  if (topRouteName(navigator) == chatRouteName(chatId)) return Future.value();
  return navigator.push(chatRoute(chatId));
}

/// The name of the route [navigator] is showing, or null if it has none.
String? topRouteName(NavigatorState navigator) {
  String? name;
  // Asks without popping: the predicate is offered the top route first, and
  // saying yes to it ends the walk before anything is removed.
  navigator.popUntil((route) {
    name = route.settings.name;
    return true;
  });
  return name;
}

/// One conversation — merged across networks or not.
///
/// The timeline is driven by [MergedTimeline], so a merged chat and a plain one
/// take exactly the same code path; a plain chat is simply a merge of one.
class ChatView extends ConsumerStatefulWidget {
  const ChatView({
    super.key,
    required this.chatId,
    this.initialEventId,
    this.preview = false,
    this.threadRootId,
    this.only,
  }) : assert(only == null || preview, 'one room of a chat is only shown');

  final String chatId;

  /// The one room of a merged chat to show, as if it were not merged.
  final SingleChat? only;

  /// Renders one thread of this conversation rather than the whole room.
  ///
  /// The same widget rather than a screen of its own, and that is the point:
  /// everything a thread needs — the bubbles, the actions, the reactions, the
  /// composer, the attachment path, the jump-to-reply — is the machinery below,
  /// and a second implementation would be three thousand lines that drift. What
  /// changes is which messages are shown, where a sent message lands, and what
  /// the bar says.
  ///
  /// The root is included in the view. A thread opened without the message it
  /// hangs off is a set of answers to a missing question.
  final String? threadRootId;

  /// A look at the conversation that does not count as having read it.
  ///
  /// Opening a chat marks it read and clears its notification, which is right
  /// — and is exactly what someone checking "who was that?" does not want,
  /// because the unread marker is the only record of what they still owe an
  /// answer to. A preview reads the same timeline through the same widget and
  /// changes nothing: no read receipt, no notification dismissed, no composer,
  /// and no action on any message.

  final bool preview;

  /// When set — a search result, a link — history loads until this event is
  /// present, the list jumps to it, and the bubble pulses. Landing at the
  /// bottom of the chat when the user asked for a specific message reads as
  /// the tap having done nothing.
  final String? initialEventId;

  @override
  ConsumerState<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends ConsumerState<ChatView> with ChatThread<ChatView> {
  @override
  List<WeftMessage> get loadedMessages => _view.messages;

  @override
  Object? get threadIdentity => _timeline;

  @override
  bool get previewing => widget.preview;

  @override
  bool get reactions => true;

  @override
  bool get searchesSenders => _inboxChat()?.isGroup ?? false;

  Chat? _inboxChat() {
    final chatId = _chatId;
    return _alone(
      ref.read(chatsProvider).value?.where((c) => c.id == chatId).firstOrNull,
    );
  }

  /// [chat], or no more of it than [ChatView.only].
  Chat? _alone(Chat? chat) {
    final only = widget.only;
    if (only == null || chat == null) return chat;
    final source = chat.sources
        .where((source) => source.roomId == only.roomId)
        .firstOrNull;
    if (source == null) return null;
    return Chat(
      id: chat.id,
      title: only.name,
      sources: [source],
      avatarUrl: only.avatarUrl,
      muted: source.muted,
    );
  }

  /// The messages to show, of [ChatView.only] alone where that is given.
  Future<MergedTimeline> _timelineFrom(
    ChatRepository repository,
    String chatId,
  ) async {
    final timeline = await repository.timelineFor(chatId);
    final only = widget.only;
    if (only == null) return timeline;
    return MergedTimeline(
      sources: [
        timeline.sources.firstWhere(
          (source) => source.roomId == only.roomId,
          orElse: () => throw StateError('That room did not open'),
        ),
      ],
    );
  }

  /// A reply folded into a thread has no bubble in the room's list; its
  /// thread's root, with the indicator leading to it, is where it lives.
  @override
  String searchTargetFor(String eventId) {
    final rootId = _view.messages
        .firstWhere((m) => m.eventId == eventId)
        .threadRootId;
    final chat = _inboxChat();
    return rootId != null &&
            chat != null &&
            !_threadGrouping(chat).messages.any((m) => m.eventId == eventId)
        ? rootId
        : eventId;
  }

  /// Null until [_open] resolves; the timeline has to be fetched before it can
  /// be read.
  MergedTimeline? _timeline;
  MergedTimelineView _view = const MergedTimelineView(
    messages: [],
    watermark: null,
    hasMoreHistory: true,
  );

  /// The timeline a page of history is being fetched for, if any.
  ///
  /// The timeline rather than a flag: on two panes the same [State] serves
  /// every chat the user clicks through, and a flag set by the chat they just
  /// left kept the one they arrived in from loading anything until the old
  /// page landed.
  MergedTimeline? _loadingFor;

  bool get _loading => _loadingFor != null && identical(_loadingFor, _timeline);

  /// Bumped by every [_open], so an open that has been overtaken — a click on
  /// the next conversation before this one's rooms had opened — can tell, and
  /// leave the screen to the newer one.
  int _openGeneration = 0;

  /// Set when the view is pointed at a different conversation, so the open
  /// that follows starts it at its newest message rather than at whatever
  /// depth the reader had scrolled the previous one to.
  bool _startAtNewest = false;

  /// Where this visit's "new messages" line goes, from the read points as
  /// they were before opening moved them. Null in a thread, and where nothing
  /// is known to be read.
  UnreadLine? _unreadLine;

  /// The line's place in the list, to scroll to and to tell when it is seen.
  final _unreadLineKey = GlobalKey();

  /// Whether the line is further up than the reader has been this visit,
  /// which is when a button leads there.
  final _unreadLineAbove = ValueNotifier<bool>(false);

  /// Set once the line has been on screen: the way to it is known.
  bool _unreadLineSeen = false;

  /// Held rather than read in [dispose], like [_drafts].
  late final OpeningReadPoints _openingReadPoints;

  /// Set when the chat cannot be opened at all; rendered instead of a timeline.
  String? _unavailable;

  /// The line under [_unavailable]; the usual two reasons when null.
  String? _unavailableHint;

  /// The link preview card above the composer, and what it will send.
  late final _linkPreview = ComposerLinkPreviewController(
    lookup: _lookupComposerPreview,
    allowed: () => _composerPreviewScope() != null,
  );

  /// Where the composer's unsent text is kept between visits. Held rather
  /// than read in [dispose], for the same reason as [_composerHandle].
  late final DraftsNotifier _drafts;

  /// The chat the composer's text is a draft for, once one has been restored.
  String? _draftChatId;

  /// Saves the draft a second after the last keystroke, so a crash or a
  /// killed app loses at most that second.
  Timer? _draftSave;

  /// A preview is a peek and a thread has a composer of its own; only the
  /// conversation itself keeps a draft.
  bool get _keepsDraft => !widget.preview && widget.threadRootId == null;

  /// The quick message being written or just written, which the bar above
  /// the composer shows; null when there is none.
  _QuickDraft? _quick;

  /// Bumped per request, so a slow answer to a request the user has since
  /// replaced or dismissed is dropped rather than put into the composer.
  int _quickGeneration = 0;

  /// Completed to abort the quick message request in flight: on Cancel, on a
  /// regenerate that replaces it, and when the conversation is left. A local
  /// model is allowed minutes for an answer, and one nobody is waiting for
  /// any more should not keep it busy for them.
  Completer<void>? _quickCancel;

  /// The reply draft the composer's AI button is writing or just wrote;
  /// null when there is none.
  _AiDraft? _aiDraft;

  /// Bumped per draft, as [_quickGeneration] is per quick message.
  int _aiGeneration = 0;

  /// Completed to abort the draft in flight: on Cancel, and when the
  /// conversation is left.
  Completer<void>? _aiCancel;

  /// The reply chips above the composer, and the newest incoming message
  /// they were asked for — asked once per message, so a chat reopened or
  /// rebuilt does not ask the model again.
  List<String> _aiChips = const [];

  /// The message the chips are for, with the rooms the chat was made of.
  String? _aiChipsFor;

  /// The rooms of the chat when it was last looked at for suggestions.
  String? _aiRooms;

  /// The leg the open reply sends on, while one is open: the quoted message's
  /// own, or the one the user picked on the chip since. Never persisted, so
  /// cancelling the reply puts the chat's own choice back. See
  /// [composerChat].
  ChatNetwork? _replyNetwork;

  /// Whether this chat's networks have been asked about their sign-in since
  /// it opened.
  bool _connectionAsked = false;

  /// When the "disconnected" hint was last shown, so a send and the bridge's
  /// refusal of it do not say the same thing twice.
  DateTime? _disconnectedHintAt;

  /// When a refusal last made this chat ask its bridge, so a burst of bounced
  /// messages asks once.
  DateTime? _refusalCheckAt;

  /// Events with a transcription in flight. On-device whisper takes seconds,
  /// and without this the button looked like it did nothing at all.
  final Set<String> _transcribing = {};

  /// Messages from blocked people the user tapped to read anyway.
  final Set<String> _revealedBlocked = {};

  /// Already written to the search index this session.
  ///
  /// Backfill hands back the *whole* loaded list each time, so indexing it
  /// wholesale meant re-writing every row on every page — synchronous SQLite
  /// on the UI thread, growing with scroll depth. That is what made scrolling
  /// progressively jankier the further back you went.
  ///
  /// Shared by every view rather than held per screen: the repository keeps a
  /// conversation's timeline between visits, and a phone builds a new screen
  /// for each one — so a per-screen set rewrote the whole loaded history every
  /// time a chat was opened.
  static final Set<String> _indexed = {};

  /// The conversation's *current* id, which is not always the one this view
  /// was opened with: merging the person folds their rooms into a
  /// `merged:<contact>` chat, and the room id this route carries stops naming
  /// anything in the inbox. Every action and lookup below goes through this,
  /// so a merge underneath an open chat re-points the view instead of
  /// stranding it on a spinner that never ends.
  String get _chatId {
    // Asked a dozen times per bubble per build, and each asking was a walk of
    // the whole inbox. The answer can only move when the inbox does, so it is
    // kept for as long as the list it was read from is the current one.
    final chats = ref.read(chatsProvider).value;
    final cached = _resolvedChatId;
    if (cached != null &&
        identical(chats, _resolvedChatIdFrom) &&
        _resolvedChatIdFor == widget.chatId) {
      return cached;
    }
    _resolvedChatIdFrom = chats;
    _resolvedChatIdFor = widget.chatId;
    final direct = chats?.where((c) => c.id == widget.chatId).firstOrNull;
    if (direct != null) return _resolvedChatId = widget.chatId;
    return _resolvedChatId =
        ref.read(chatRepositoryProvider).chatForRoom(widget.chatId)?.id ??
        widget.chatId;
  }

  String? _resolvedChatId;
  String? _resolvedChatIdFor;
  List<Chat>? _resolvedChatIdFrom;

  /// What the open timeline was built for, to notice when [_chatId] moves.
  String? _timelineChatId;

  /// The repository's merge composition when the timeline was opened.
  int _timelineEpoch = 0;

  /// The repository the timeline was opened from. Sennit Web gets a new one
  /// each time the link to the phone comes back, and a timeline from the old
  /// one never moves again: a message sent just before the link dropped kept
  /// its clock while the phone showed it sent.
  ChatRepository? _timelineRepository;

  /// Held rather than read back in [dispose], where `ref` is already unsafe:
  /// a `ConsumerState` is unmounted before its `dispose` runs, and reading a
  /// provider through a dead `BuildContext` throws.
  late final ComposerHandle _composerHandle;

  /// Where text from "Send a message to … saying …" waits for this
  /// conversation; see [_takePrefill].
  late final ComposerPrefill _prefill;

  /// Held for the same reason, for the jump-to-latest shortcut.
  late final LatestMessageHandle _latestHandle;

  /// Held for the same reason as [_composerHandle]: [dispose] has to say this
  /// conversation is no longer on screen, and cannot read a provider to do it.
  late final OpenChats _openChats;

  /// Read in [initState] for the same reason: [dispose] closes the media
  /// windows this chat opened, and `ref` is gone by then.
  late final MediaWindows _mediaWindows;

  /// The chat this view has reported as on screen, if any.
  String? _onScreenChatId;

  /// Tells the notification path which conversation this view is showing, so
  /// a message arriving in it is not announced over the top of itself. A
  /// preview is a peek, not a read, and reports nothing.
  void _reportOnScreen(String? chatId) {
    if (widget.preview || chatId == _onScreenChatId) return;
    final previous = _onScreenChatId;
    if (previous != null) _openChats.leave(previous);
    if (chatId != null) _openChats.enter(chatId);
    _onScreenChatId = chatId;
  }

  @override
  void initState() {
    super.initState();
    _openChats = ref.read(openChatsProvider);
    _openingReadPoints = ref.read(openingReadPointsProvider);
    _mediaWindows = ref.read(mediaWindowsProvider);
    _composerHandle = ref.read(composerHandleProvider)
      ..register(this, composerFocus, chatId: () => _chatId);
    _latestHandle = ref.read(latestMessageHandleProvider);
    // A preview is a peek over a conversation that is still open underneath;
    // the key belongs to that one.
    if (!widget.preview) {
      _latestHandle.register(
        this,
        isAway: () => awayFromLatest.value,
        jump: jumpToLatest,
      );
    }
    // Every sync re-emits the chat list, which makes it the heartbeat this
    // view needs: until now nothing refreshed [_view] when the *other side*
    // did something, so an incoming message — a bridge bot answering a
    // command, most visibly — appeared only after reopening the chat or
    // touching it in a way that happened to call [_refresh].
    ref.listenManual(chatsProvider, (_, _) => _syncRefresh());
    ref.listenManual(bridgeRefusalsProvider, (_, next) {
      if (next.value case final refusal?) unawaited(_onBridgeRefusal(refusal));
    });
    composer.addListener(_onComposerChanged);
    awayFromLatest.addListener(_readArrivals);
    _lifecycle = AppLifecycleListener(
      onResume: () {
        _takeUnsentReply();
        _readArrivalsAfterFrame();
      },
    );
    _open();
    _drafts = ref.read(draftsProvider.notifier);
    _carrier = ref.read(chatStateCarrierProvider)
      ..restored.addListener(_onStateRestored)
      ..saving.addListener(_saveDraft);
    _restoreDraft();
    _prefill = ref.read(composerPrefillProvider)..addListener(_takePrefill);
    _takePrefill();
  }

  /// Puts text a voice assistant dictated for this conversation into the
  /// composer, unsent.
  ///
  /// Added after anything already typed rather than over it: a draft the user
  /// was halfway through is theirs, and the dictated words are easier to
  /// delete than the draft is to retype. A preview is a peek and takes
  /// nothing, so the text waits for the conversation itself.
  void _takePrefill() {
    if (!mounted || widget.preview) return;
    if (_prefill.takeAnswer({widget.chatId, _chatId})) {
      composerFocus.requestFocus();
    }
    final text = _prefill.take({widget.chatId, _chatId});
    if (text == null) return;
    final current = composer.text.trimRight();
    // Already there: a greeting is also kept as the chat's draft, which the
    // composer restored before this ran.
    if (current.endsWith(text.trim())) return;
    final next = current.isEmpty ? text : '$current $text';
    composer.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  /// Puts what was left unsent in this conversation back into the composer.
  void _restoreDraft() {
    if (!_keepsDraft) return;
    final chatId = _chatId;
    _draftChatId = chatId;
    // Typed for a merged chat of which nobody knows yet who it is now: it
    // waits for that, and is not for whoever is on screen here.
    final waits = _carrier.waitsUnder(widget.chatId);
    final text = _drafts.draftFor({chatId, if (!waits) widget.chatId});
    _savedText = '';
    if (text == null || composer.text.isNotEmpty) return;
    _showDraft(text);
  }

  /// Each chat has its own unsent text again.
  void _onStateRestored() {
    final chatId = _draftChatId;
    // Not where the chat on screen is another by now: [_followDraft] comes.
    if (!mounted || chatId == null || chatId != _chatId) return;
    if (composerContext?.mode == ComposerMode.edit) return;
    final own = _drafts.draftFor({chatId}) ?? '';
    final typed = composer.text;
    if (typed == _savedText) return _showDraft(own);
    // Typed in this moment: that stays, behind it.
    _showDraft(
      typed.startsWith(_savedText)
          ? _joinTexts(own, typed.substring(_savedText.length))
          : _joinTexts(own, typed),
    );
    _saveDraft();
  }

  /// What the composer held when it last was what is stored. Anything else in
  /// it was typed since.
  String _savedText = '';
  late final ChatStateCarrier _carrier;

  void _showDraft(String text) {
    _savedText = text;
    if (composer.text == text) return;
    composer.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// Adds a reply typed into a notification of this chat that was not sent,
  /// while the chat was open behind it.
  void _takeUnsentReply() {
    final chatId = _draftChatId;
    if (chatId == null || composerContext?.mode == ComposerMode.edit) return;
    final reply = _drafts.takeUnsentReplies({chatId, widget.chatId});
    if (reply == null) return;
    final current = composer.text;
    final next = current.trim().isEmpty ? reply : '$current\n$reply';
    composer.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  /// Merges this conversation with another the user picks. The view follows
  /// it to its new id by itself.
  void _mergeWithAnother(MergeSide side) {
    // What was typed a moment ago is part of what is merged.
    _saveDraft();
    unawaited(
      ref.read(mergeStarterProvider)(
        context,
        anchor: side,
        // Clear of the composer, which has the unsent text in it.
        lift: 88,
      ),
    );
  }

  /// Keeps the composer's text as the draft; [leaving] also shows it in the
  /// inbox.
  ///
  /// Not while editing: the composer then holds a sent message's words, and
  /// the draft from before the edit is the one worth keeping.
  void _saveDraft({bool leaving = false}) {
    _draftSave?.cancel();
    final chatId = _draftChatId;
    if (chatId == null || composerContext?.mode == ComposerMode.edit) return;
    _savedText = composer.text;
    if (leaving) {
      _drafts.keep(chatId, composer.text);
    } else {
      _drafts.save(chatId, composer.text);
    }
  }

  /// Who is typing and whether the peer is online, refreshed per sync tick.
  ///
  /// A notifier rather than state: in a live group someone starts or stops
  /// typing every few seconds, and as `setState` each of those rebuilt the
  /// whole conversation — every bubble on screen, and the thread grouping
  /// under them — for a change to one line of the bar and one row of the list.
  /// Arriving between two keystrokes, that rebuild is what made typing
  /// stutter in exactly the conversations people type in. Only the bar and
  /// the typing row listen.
  final _presence = ValueNotifier<_Presence>(const _Presence());

  /// Rate-limits the outgoing typing signal: one every few seconds while the
  /// user keeps writing, an immediate "stopped" when the field empties. The
  /// 25s server-side timeout picks up a signal a killed process never
  /// retracted.
  DateTime _typingSentAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _typingSent = false;

  void _onComposerChanged() {
    _linkPreview.textChanged(composer.text);
    if (_draftChatId != null) {
      _draftSave?.cancel();
      _draftSave = Timer(const Duration(seconds: 1), _saveDraft);
    }
    final repository = ref.read(chatRepositoryProvider);
    final hasText = composer.text.trim().isNotEmpty;
    // Sent, or deleted by hand: the bar's "check it, then send" is about a
    // draft that is no longer there.
    if (!hasText && _quick != null && !_quick!.busy) {
      setState(() => _quick = null);
    }
    if (!hasText && _aiDraft != null && !_aiDraft!.busy) {
      setState(() => _aiDraft = null);
    }
    if (hasText) {
      final now = DateTime.now();
      if (now.difference(_typingSentAt) > const Duration(seconds: 4)) {
        _typingSentAt = now;
        _typingSent = true;
        unawaited(
          repository.setTyping(_chatId, typing: true).catchError((Object e) {}),
        );
      }
    } else if (_typingSent) {
      _typingSent = false;
      _typingSentAt = DateTime.fromMillisecondsSinceEpoch(0);
      unawaited(
        repository.setTyping(_chatId, typing: false).catchError((Object e) {}),
      );
    }
  }

  /// What of the loaded view can change underneath us between syncs.
  ///
  /// Cheap fingerprint rather than deep equality: recomputing the merged view
  /// is O(loaded) and fine, but rebuilding the tree on every sync of every
  /// unrelated room is a scroll hitch the reader can feel. Reactions and edits
  /// are folded in so a remote edit updates the open bubble too, and so is
  /// where each of the user's own messages stands: a send that is not the
  /// newest message changes neither the count nor the newest id when its
  /// clock turns into a tick. So is how many messages still wait for their
  /// key: one arriving decrypts a message in place, and nothing else here
  /// moves when it does; a picture message that gets loaded is the same case.
  /// And so is what everybody is called, which changes
  /// when the user merges or renames a contact.
  int _viewFingerprint(MergedTimelineView view) {
    var reactions = 0;
    var edited = 0;
    var redacted = 0;
    var locked = 0;
    var own = 0;
    var names = ref.read(chatRepositoryProvider).peopleRevisionOrZero;
    for (final m in view.messages) {
      names = Object.hash(names, m.senderName);
      reactions += m.reactions.length;
      if (m.isEdited) edited++;
      if (m.redacted) redacted++;
      if (m.undecryptable) locked++;
      if (m.mms case final mms?) locked = Object.hash(locked, m.eventId, mms);
      if (m.isOwn) own = Object.hash(own, m.eventId, m.deliveryState);
    }
    return Object.hash(
      view.messages.length,
      view.messages.firstOrNull?.eventId,
      reactions,
      edited,
      redacted,
      locked,
      own,
      names,
      view.hasMoreHistory,
      Object.hashAll(view.holes),
    );
  }

  /// Keeps the composer with the chat on screen after a merge, or the end of
  /// one, gave it another id.
  ///
  /// What was typed stays with the chat it was typed for. Where that came
  /// apart and the other side is on screen here, the text goes on with the
  /// contact, and this one shows its own. While nobody has said who the
  /// contact is, it waits under the id it was typed for.
  ///
  /// What was unsent in the chat this one was merged with arrives too.
  void _followDraft() {
    final old = _draftChatId;
    if (old == null) return;
    final repository = ref.read(chatRepositoryProvider);
    final shown = _chatId;
    if (shown == old || !_isListed(shown)) return;
    _draftSave?.cancel();
    final contact = repository.chatForRoom(old)?.id;
    if (contact != shown) _stopWriting();
    _carrier.follow();
    _draftChatId = shown;

    final composing = composerContext;
    final owner = composing == null
        ? null
        : repository.chatForRoom(composing.message.roomId)?.id;
    if (composing?.mode == ComposerMode.edit) {
      if (owner == shown) return;
      // The message that was being edited is not in this chat any more.
      if (owner != null && composer.text.trim() != _textAtContext.trim()) {
        _drafts.keep(
          owner,
          _joinTexts(_drafts.draftFor({owner}), composer.text),
        );
      }
      _leaveComposerContext();
      _showDraft(_drafts.draftFor({shown}) ?? '');
      return;
    }

    // An answer is for whoever wrote what it answers. Begun over text that was
    // there before, nobody can say.
    final typedFor = contact ?? old;
    final keeper = owner != null && _textAtContext.trim().isEmpty
        ? owner
        : typedFor;
    _keepTyped(from: typedFor, to: keeper);
    if (composing != null && (owner != shown || keeper != shown)) {
      _leaveComposerContext();
    }
    _showDraft(_drafts.draftFor({shown}) ?? '');
  }

  /// Files what the composer holds under [to], and takes it from [from],
  /// where it was until now.
  void _keepTyped({required String from, required String to}) {
    final text = composer.text.trim();
    final had = _savedText.trim();
    final stored = _drafts.draftFor({from}) ?? '';
    final known = had.isNotEmpty && stored.contains(had);
    if (from == to) {
      if (text == had || (text.isNotEmpty && stored.contains(text))) return;
      _drafts.keep(
        to,
        known ? stored.replaceFirst(had, text) : _joinTexts(stored, text),
      );
      return;
    }
    if (text.isEmpty) return;
    if (known) _drafts.keep(from, stored.replaceFirst(had, '').trim());
    _drafts.keep(to, _joinTexts(_drafts.draftFor({to}), text));
  }

  static String _joinTexts(String? first, String second) => [
    for (final text in [first ?? '', second])
      if (text.trim().isNotEmpty) text.trim(),
  ].join('\n');

  void _leaveComposerContext() {
    _linkPreview.reset();
    setState(() {
      composerContext = null;
      _replyNetwork = null;
    });
  }

  /// Ends what the AI is writing into this composer: it is for a chat that is
  /// not on screen any more.
  void _stopWriting() {
    if (_aiDraft != null) _dismissAiDraft();
    if (_quick != null) _dismissQuickMessage();
  }

  /// The chat on screen, where everybody [begun] was with is still in it. What
  /// was begun for a chat that came apart since must not go to one of them.
  Chat? _stillFor(Chat begun) {
    final now = _currentChat();
    return now != null && now.roomIds.toSet().containsAll(begun.roomIds)
        ? now
        : null;
  }

  /// Whether to send what was begun in [begun]. Asks, naming who would get it,
  /// when that chat came apart meanwhile.
  Future<bool> _staysFor(Chat begun) async {
    if (_stillFor(begun) != null) return true;
    final now = _currentChat();
    if (now == null) {
      showMessage(context.l10n.chatChangedNotSent);
      return false;
    }
    return await confirmSendTo(context, now.title) && mounted;
  }

  void _syncRefresh() {
    if (!mounted) return;
    _followDraft();
    if (_awaitsRooms || (_timeline == null && _unavailable != null)) {
      // Whatever kept it from opening may be over: this is what makes a chat
      // called unavailable a moment too early open by itself.
      if (!_opening && _isListed(_chatId)) unawaited(_open());
      return;
    }
    // The conversation was merged (or unmerged) underneath this view: its id
    // moved, and the open timeline covers the wrong set of rooms. Reopen on
    // the new id — this is what turned the back-from-merge spinner into a
    // conversation again.
    final repository = ref.read(chatRepositoryProvider);
    if (_timelineChatId != null &&
        (_timelineChatId != _chatId ||
            _timelineEpoch != repository.timelineEpoch ||
            !identical(_timelineRepository, repository))) {
      _open();
      return;
    }
    // Ephemeral state rides the same heartbeat but not the same
    // fingerprint: someone starting to type changes no message.
    // Of a merged chat, neither says on which network.
    final alone = widget.only != null;
    final typing = alone ? const <String>[] : repository.typingIn(_chatId);
    final peer = alone ? null : repository.presenceFor(_chatId);
    final online = peer?.online ?? false;
    final lastSeen = peer?.lastActiveAt;
    final presence = _presence.value;
    if (!listEquals(typing, presence.typing) ||
        online != presence.online ||
        lastSeen != presence.lastSeen) {
      _presence.value = _Presence(
        typing: typing,
        online: online,
        lastSeen: lastSeen,
      );
    }
    // Receipts too. The ticks and the per-topic unread counts are read
    // straight off the repository while the list builds, and nothing about a
    // receipt arriving changes a message or the conversation's row — so this
    // is the only place that can notice one. It used to be noticed by
    // accident: the screen watched the whole inbox and so rebuilt, bubbles and
    // all, after every sync of every room.
    //
    // The other side's receipts move only the ticks and the "Seen" line under
    // the user's own bubbles, and in a group they move on nearly every sync —
    // each member reading each message — so only those bubbles listen. The
    // user's own receipts decide the per-topic unread counts the thread
    // grouping is built from, and still rebuild the view.
    final peerReceipts = _peerReceiptFingerprint(repository);
    if (peerReceipts != _peerReceipts.value) {
      _peerMarkers = repository.peerReadUpTo(_chatId);
      _peerReceipts.value = peerReceipts;
    }
    final ownReceipts = _ownReceiptFingerprint(repository);
    if (ownReceipts != _ownReceipts) {
      setState(() => _ownReceipts = ownReceipts);
    }
    final timeline = _timeline;
    if (timeline == null) return;
    final next = timeline.view();
    if (_viewFingerprint(next) == _viewFingerprint(_view)) return;
    // A gap in the sync empties a room but for its newest messages, and
    // nobody has to scroll for the rest of the screen.
    final fewer = next.messages.length < _view.messages.length;
    if (_loading && _askedFor) holdReader();
    setState(() => _view = next);
    if (fewer) _topUpHistory();
    _indexNewMessages(next.messages);
    _readArrivals();
  }

  /// Where everyone else has read up to, as one number; what the user's own
  /// bubbles listen to for their ticks.
  final _peerReceipts = ValueNotifier<int>(0);

  /// Where the local user has read up to, as one number.
  int _ownReceipts = 0;

  int _peerReceiptFingerprint(ChatRepository repository) {
    var hash = 0;
    for (final marker in repository.peerReadUpTo(_chatId)) {
      hash = Object.hash(hash, marker.roomId, marker.userId, marker.eventId);
    }
    return hash;
  }

  /// Threaded receipts included: a topic read on another device has to
  /// lose its badge here too.
  int _ownReceiptFingerprint(ChatRepository repository) =>
      repository.ownReadFingerprintOf(_chatId);

  @override
  void didUpdateWidget(ChatView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chatId == widget.chatId) return;
    // A search is about the conversation it was typed in. On a two-pane
    // window this state serves the next chat clicked, which the matches
    // say nothing about.
    closeSearch();
    // Another conversation in the same pane. Nothing of the last one may be
    // drawn under this one's name while its rooms open: not its messages, not
    // its spinner, and not its keys, which would otherwise pile up for every
    // bubble of every chat clicked through.
    _timeline = null;
    _unavailable = null;
    _stopAwaitingRooms();
    _view = const MergedTimelineView(
      messages: [],
      watermark: null,
      hasMoreHistory: true,
    );
    messageKeys.clear();
    highlightEventId = null;
    _unreadLine = null;
    _unreadLineSeen = false;
    _unreadLineAbove.value = false;
    _openingReadPoints.forget(oldWidget.chatId);
    _lens.choose(ChatLens.all, const []);
    _startAtNewest = true;
    // The composer's text and what it was answering belong to the chat that
    // was left; the next one gets its own draft back.
    final left = _draftChatId;
    final contact = left == null
        ? null
        : ref.read(chatRepositoryProvider).chatForRoom(left)?.id;
    if (contact != null && contact != left) {
      // It came apart, and the pane went on to one of the two before this
      // view had looked.
      _draftSave?.cancel();
      if (composerContext?.mode != ComposerMode.edit) {
        _keepTyped(from: contact, to: contact);
      }
    } else {
      _saveDraft(leaving: true);
    }
    _draftChatId = null;
    composer.clear();
    _linkPreview.reset();
    composerContext = null;
    _replyNetwork = null;
    _open();
    _restoreDraft();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inView = TickerMode.valuesOf(context).enabled;
    if (inView == _inView) return;
    _inView = inView;
    if (inView) _readArrivalsAfterFrame();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    awayFromLatest.removeListener(_readArrivals);
    // Released before the node is disposed, and only if this widget still holds
    // the handle: pushing a conversation over another builds the new one first,
    // so an unconditional release here would clear the registration the
    // incoming screen has already made.
    _composerHandle.release(this);
    _latestHandle.release(this);
    _prefill.removeListener(_takePrefill);
    _carrier
      ..restored.removeListener(_onStateRestored)
      ..saving.removeListener(_saveDraft);
    _reportOnScreen(null);
    _openingReadPoints.forget(widget.chatId);
    _unreadLineAbove.dispose();
    // The photos and documents this chat lifted into windows of their own go
    // with it: they were opened to be looked at beside it.
    unawaited(_mediaWindows.closeFor(this));
    // A conversation left before it arrived.
    _stopWaitingForChat();
    _stopAwaitingRooms();
    _saveDraft(leaving: true);
    _linkPreview.dispose();
    _presence.dispose();
    _peerReceipts.dispose();
    _toppingUp.dispose();
    _cancelQuickRequest();
    _cancelAiRequest();
    super.dispose();
  }

  /// Whether an [_open] is under way, so the heartbeat does not start over
  /// one that is only slow.
  bool get _opening => _opensRunning > 0;
  int _opensRunning = 0;

  Future<void> _open() async {
    _opensRunning++;
    try {
      await _openNow();
    } finally {
      _opensRunning--;
    }
  }

  Future<void> _openNow() async {
    final generation = ++_openGeneration;
    _roomsRetry?.cancel();
    // The user is here now: loading other chats ahead of time stops, and the
    // network is this one's. What it already fetched for this chat stays.
    if (!widget.preview) ref.read(chatPrefetcherProvider)?.cancel();
    // Overtaken by a newer open, or gone. Checked after every wait: the rooms
    // of a chat clicked a moment ago can take longer to open than those of
    // the chat clicked after it, and the slow answer landing last put the
    // wrong conversation under the newer one's name.
    bool overtaken() => !mounted || generation != _openGeneration;
    // A chat id can name something that isn't there: deep links arrive from
    // outside the app's control, and a link may be stale, be for an account
    // that has since left the room, or simply be wrong. Failing here must be a
    // rendered state, not an unhandled exception.
    // Cleared per conversation, not per widget: on a two-pane desktop the same
    // [State] serves every chat the user clicks through, and without this the
    // newest message of the chat they just *opened* would be announced as one
    // that had arrived.
    announcedEventId = null;
    // Per conversation too: the count was the last chat's news.
    countedEventId = null;
    arrivedWhileAway.value = 0;
    final chatId = _chatId;
    _timelineChatId = chatId;
    final repository = ref.read(chatRepositoryProvider);
    _timelineRepository = repository;
    _reportOnScreen(chatId);
    // Before the first wait, and once a visit: a reopening after a merge or a
    // new key finds the chat already read.
    if (_unreadLine == null && widget.threadRootId == null) {
      final points = _openingReadPoints.take(repository, chatId);
      if (points.isNotEmpty) _unreadLine = UnreadLine(points);
    }
    try {
      _timelineEpoch = repository.timelineEpoch;
      var timeline = await _timelineFrom(repository, chatId);
      if (overtaken()) return;
      // Before anything is drawn, and over what the timeline holds as well as
      // what the index does: a message that arrived while this chat was closed
      // has never been indexed, and a sweep of the index alone drew it a day
      // past its deletion. The sweeper returns immediately for a chat with no
      // policy, which is nearly every chat.
      final swept = await ref
          .read(retentionSweeperProvider)
          ?.sweepChat(chatId, loaded: timeline.view().messages);
      if (overtaken()) return;
      if (swept != null && swept.forgotten > 0) {
        // Forgetting invalidated the timeline; the reopened one leaves the
        // deleted messages out.
        _timelineEpoch = repository.timelineEpoch;
        timeline = await _timelineFrom(repository, chatId);
        if (overtaken()) return;
      }
      _stopAwaitingRooms();
      setState(() {
        _timeline = timeline;
        _historyFailed = false;
        _unavailable = null;
        _view = timeline.view();
      });
      _threadRoom ??= _view.messages
          .where((m) => m.eventId == widget.threadRootId)
          .firstOrNull
          ?.roomId;
      if (_startAtNewest && threadScroll.hasClients) threadScroll.jumpTo(0);
      _startAtNewest = false;
      _readTo = _newestFromOthers;
      _keepUnread = false;
      // The one thing a preview must not do. Everything else about this
      // screen is the same in both modes, which is the point of the flag.
      // A thread is read once its root is in, below — reading the room here
      // would mark every other topic in it read as well. A repository with
      // no threaded receipts has only the room to mark, and marks it.
      if (!widget.preview) {
        if (widget.threadRootId == null || !repository.readsThreads) {
          _readConversation(chatId);
        } else {
          unawaited(ref.read(conversationClearerProvider).clear(chatId));
        }
      }
      _indexNewMessages(_view.messages);
      // Only what the screen is short of. This used to fetch a page on every
      // open, and the repository keeps a timeline between visits — so each
      // return to a chat pulled, mapped and indexed another thirty messages,
      // and the chats people go back to most grew the heaviest to open.
      // After a jump or a thread's root, which page the same timeline for
      // themselves and must not race a second pager over it.
      if (widget.initialEventId != null) await _jumpTo(widget.initialEventId!);
      if (overtaken()) return;
      await _reachThreadRoot();
      if (overtaken()) return;
      _readThread();
      _topUpHistory();
    } on ArgumentError {
      if (overtaken()) return;
      // Not gone — not *yet*. This is the cold-start case, and a notification
      // tap is how it is reached: the link routes straight here while the
      // inbox is still being folded together, so the conversation the link
      // names turns up a moment *after* the screen has asked for it. Giving
      // the verdict on the first look is what put "not in your inbox" over a
      // chat that was about to be there, on every tap of a notification that
      // had cold-started Sennit.
      //
      // Waiting draws as the same spinner an unsynced chat already shows, and
      // the wait is bounded: a link that is genuinely stale still says so, a
      // couple of seconds later.
      final arrived = await _awaitChatArrival(chatId);
      // A conversation opened *over* this one while the wait ran — a merge
      // re-pointing the view, the desktop's second pane moving on — owns the
      // screen now, and this attempt has nothing left to say about it.
      if (overtaken() || _timelineChatId != chatId) return;
      if (arrived) {
        await _open();
        return;
      }
      _stopAwaitingRooms();
      setState(() {
        _unavailable = context.l10n.chatUnavailableNotInInbox;
        _unavailableHint = null;
      });
    } on StateError catch (error) {
      // Listed, but none of its rooms opened. Its words are for the log: they
      // are English and name the chat by its id.
      debugPrint('weft: a chat did not open: ${error.runtimeType}');
      if (overtaken()) return;
      _awaitRooms();
    }
  }

  /// Whether the chat is in the inbox while none of its rooms opens. The
  /// screen says it is loading, and tries again on its own.
  bool _awaitsRooms = false;
  Timer? _roomsRetry;
  Timer? _roomsGrace;

  void _awaitRooms() {
    if (_unavailable == null && !_awaitsRooms) {
      setState(() => _awaitsRooms = true);
      _startRoomsGrace();
    }
    _roomsRetry?.cancel();
    _roomsRetry = Timer(
      _unavailable == null
          ? const Duration(seconds: 2)
          : const Duration(seconds: 15),
      () => unawaited(_open()),
    );
  }

  void _startRoomsGrace() {
    _roomsGrace?.cancel();
    _roomsGrace = Timer(_chatArrivalGrace, () {
      if (!mounted || !_awaitsRooms) return;
      if (_receivingFirstSync) return _startRoomsGrace();
      setState(() {
        _awaitsRooms = false;
        _unavailable = context.l10n.chatUnavailableNoRooms;
        _unavailableHint = context.l10n.chatUnavailableNoRoomsHint;
      });
    });
  }

  void _stopAwaitingRooms() {
    _roomsRetry?.cancel();
    _roomsGrace?.cancel();
    _awaitsRooms = false;
  }

  bool get _receivingFirstSync => switch (ref.read(chatRepositoryProvider)) {
    final FirstSyncState state => state.receivingFirstSync,
    _ => false,
  };

  /// Whether the inbox has [chatId]: by its id, as one of a chat's rooms, or
  /// by an id a merged chat had before.
  bool _isListed(String chatId, [List<Chat>? chats]) =>
      (chats ?? ref.read(chatsProvider).value ?? const <Chat>[]).any(
        (c) => c.id == chatId || c.roomIds.contains(chatId),
      ) ||
      ref.read(chatRepositoryProvider).chatForRoom(chatId) != null;

  /// How long a conversation has to appear before the screen calls it missing.
  ///
  /// Long enough to cover a cold start — the inbox rebuild is debounced to
  /// 1.5s while the first sync storm lands — and short enough that a link to a
  /// room the account really has left is answered rather than spun on.
  static const _chatArrivalGrace = Duration(seconds: 8);

  /// The conversation [_awaitChatArrival] has already waited for.
  ///
  /// One wait per id: once the inbox has produced it, a later failure to open
  /// it is a real absence and not a slow start, and a second wait would only
  /// put the spinner back over an answer the user already has.
  String? _awaitedChatId;

  StreamSubscription<List<Chat>>? _arrivalSub;
  Timer? _arrivalTimer;
  Completer<bool>? _arrival;

  /// Ends a wait in progress, answering "not there" to whoever is holding it.
  ///
  /// Called on dispose as well as on every outcome: a wait that outlived its
  /// screen would keep a chat-list subscription open for an answer nothing is
  /// going to read, and leave [_open] suspended forever on a completer no one
  /// completes.
  void _stopWaitingForChat({bool arrived = false}) {
    _arrivalTimer?.cancel();
    _arrivalTimer = null;
    unawaited(_arrivalSub?.cancel());
    _arrivalSub = null;
    final arrival = _arrival;
    _arrival = null;
    if (arrival != null && !arrival.isCompleted) arrival.complete(arrived);
  }

  /// Whether [chatId] turned up in the inbox within [_chatArrivalGrace].
  ///
  /// Matched on the room ids too, not only on [Chat.id]: a deep link carries
  /// the id the chat had when the link was made, and a merge since then —
  /// or one that lands as part of the very sync being waited for — folds that
  /// room into a `merged:` conversation under a different id. [_chatId]
  /// re-resolves it on the retry; this only has to notice it is there.
  Future<bool> _awaitChatArrival(String chatId) {
    // Two opens of the same conversation can race — the chat-list heartbeat
    // reopens, and so does a rebuilt route — and they wait on one answer
    // rather than one of them being told "not there" while the other is still
    // looking.
    final pending = _arrival;
    if (_awaitedChatId == chatId) {
      return pending?.future ?? Future.value(false);
    }
    // The inbox already holds it, so its absence is not what the open
    // stumbled on and waiting would wait for something that is here. Answer
    // rather than retry.
    if (_isListed(chatId)) return Future.value(false);
    _stopWaitingForChat();
    _awaitedChatId = chatId;

    final arrival = _arrival = Completer<bool>();
    _arrivalSub = ref
        .read(chatRepositoryProvider)
        .watchChats()
        .listen(
          (chats) {
            if (_isListed(chatId, chats)) _stopWaitingForChat(arrived: true);
          },
          // A chat list that ends or fails is never going to produce it, and
          // sitting out the grace period for a stream that has stopped
          // talking only delays the same answer.
          onDone: _stopWaitingForChat,
          onError: (Object _) => _stopWaitingForChat(),
        );
    _startArrivalGrace();
    return arrival.future;
  }

  void _startArrivalGrace() {
    _arrivalTimer = Timer(_chatArrivalGrace, () {
      // On a device that has only just signed in, everything is on its way.
      if (mounted && _receivingFirstSync) return _startArrivalGrace();
      _stopWaitingForChat();
    });
  }

  /// Pages back until the open thread's root is loaded, or gives up and says so.
  ///
  /// A thread is opened from an indicator, so the root was on screen a moment
  /// ago — but the thread view is a *fresh* timeline, paginated from the newest
  /// end, and a topic whose first message was posted a thousand messages ago is
  /// a long way back from there. Without this the screen opens on the replies
  /// alone, which reads as a set of answers to a missing question.
  ///
  /// Bounded, and the bound has a rendered outcome rather than a silent one: a
  /// root that has been redacted, or that is older than the history the server
  /// still holds, is never going to arrive, and a view that paged for it
  /// forever would spin on a thread the user cannot open.
  Future<void> _reachThreadRoot({int maxRounds = 40}) async {
    final rootId = widget.threadRootId;
    final timeline = _timeline;
    if (rootId == null || timeline == null) return;

    var rounds = 0;
    while (!_view.messages.any((m) => m.eventId == rootId) &&
        timeline.hasMoreHistory &&
        rounds++ < maxRounds) {
      final next = await _olderPage(timeline);
      if (!mounted || !identical(timeline, _timeline)) return;
      if (next == null) break;
      setState(() => _view = next);
    }

    if (!mounted || !identical(timeline, _timeline)) return;
    if (_view.messages.any((m) => m.eventId == rootId)) return;
    setState(() {
      _unavailable = context.l10n.threadUnavailable;
      _unavailableHint = null;
    });
  }

  /// Marks the open conversation read and takes it down everywhere else.
  ///
  /// Here rather than on the inbox tile that used to own it, because the tile
  /// is only one of the doors: a notification tap routes through the deep-link
  /// handler straight to this screen, a deeplink does the same, and a
  /// conversation the user is reading kept both its badge and its row in the
  /// shade. The badge outliving the visit is also why a reply looked like it
  /// had marked the chat unread — the count was the old one, still standing.
  ///
  /// The clear goes through [ConversationClearer] rather than straight to the
  /// dismisser, because the shade is only one of three surfaces showing this
  /// conversation: the watch and the home screen widget read the snapshot, and
  /// they clear by it being republished rather than by anything being
  /// cancelled. A phone that looks caught up while the wrist keeps buzzing is
  /// worse than one that clears nothing.
  ///
  /// Both calls are fire-and-forget: a receipt that fails to reach the
  /// homeserver must not stop the messages from being drawn. The clear is
  /// sequenced *after* the read so the republished snapshot is built from a
  /// chat list that already has the count at zero.
  void _readConversation(String chatId, {bool arrival = false}) {
    final clearer = ref.read(conversationClearerProvider);
    unawaited(
      ref
          .read(chatRepositoryProvider)
          // The room's own timeline: the threads under it are read by opening
          // them, and a reply waiting in one stays waiting — in the inbox's
          // list of unread threads and on the topic's indicator.
          .markMainTimelineReadOf(chatId, keepFlagged: arrival)
          .catchError(
            (Object error) =>
                debugPrint('weft: could not mark $chatId read: $error'),
          )
          .whenComplete(() => clearer.clear(chatId)),
    );
  }

  /// Hears the app come back to the foreground, for [_readArrivals].
  late final AppLifecycleListener _lifecycle;

  /// Whether this screen is the one showing: not under another page, in a tab
  /// behind another one, or below the app lock.
  bool _inView = false;

  /// The newest message from someone else that has been marked read.
  String? _readTo;

  /// The user marked this conversation unread while in it, so nothing short of
  /// opening it again reads it.
  bool _keepUnread = false;

  String? get _newestFromOthers =>
      _view.messages.where((m) => !m.isOwn).firstOrNull?.eventId;

  /// Marks read what landed since the conversation was opened, once the user
  /// has it in front of them.
  ///
  /// Opening used to be the only thing that read a conversation, so whoever
  /// was answering in real time never saw a tick, and the badge was back the
  /// moment the user left.
  ///
  /// In front of them means all three: the app in the foreground, this screen
  /// showing, and the list near its newest message. Whichever comes last calls
  /// this again. A receipt tells the other side something, so a message nobody
  /// has looked at must not send one.
  void _readArrivals() {
    if (!mounted || widget.preview || _timeline == null || !_inView) return;
    if (awayFromLatest.value || !_openChats.isOpen(_chatId)) return;
    if (widget.threadRootId != null &&
        ref.read(chatRepositoryProvider).readsThreads) {
      _readThread();
      return;
    }
    final newest = _newestFromOthers;
    if (newest == null || newest == _readTo || _keepUnread) return;
    _readTo = newest;
    _readConversation(_chatId, arrival: true);
  }

  /// [_readArrivals] once the next frame is drawn: coming back to the app may
  /// bring up the lock, and only the build says so.
  void _readArrivalsAfterFrame() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _readArrivals())
      ..ensureVisualUpdate();
  }

  /// The newest event of the open thread already receipted, so a rebuild
  /// with nothing new in the thread sends nothing.
  String? _threadReadTo;

  /// Marks the open thread read up to its newest message — that thread and
  /// no other.
  ///
  /// Nothing until the root is loaded: the root is what says which room of
  /// a merged conversation the thread is in.
  void _readThread() {
    final rootId = widget.threadRootId;
    if (rootId == null || widget.preview) return;
    final messages = threadMessages(
      messages: _view.messages,
      rootEventId: rootId,
    );
    if (messages.isEmpty || messages.first.eventId != rootId) return;
    final newest = messages.last;
    if (newest.eventId == _threadReadTo) return;
    _threadReadTo = newest.eventId;
    unawaited(
      ref
          .read(chatRepositoryProvider)
          .markThreadReadIn(
            _chatId,
            messages.first.roomId,
            rootId,
            eventId: newest.eventId,
          )
          .catchError(
            (Object error) =>
                debugPrint('weft: could not mark thread $rootId read: $error'),
          ),
    );
  }

  /// What of the chat is looked at, in a design that has chips for it.
  final _lens = ChatLensView();

  /// Chooses a lens. From the newest on, since the list is another one.
  void _look(ChatLens lens) {
    if (lens == _lens.lens) return;
    setState(() => _lens.choose(lens, _shownCache?.shown ?? const []));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && threadScroll.hasClients) threadScroll.jumpTo(0);
    });
  }

  /// A message the lens leaves out is shown among all of them.
  @override
  void showEvent(String eventId, {bool hold = false, GlobalKey? at}) {
    if (!drawnMessages.any((m) => m.eventId == eventId)) {
      _lens.choose(ChatLens.all, const []);
    }
    super.showEvent(eventId, hold: hold, at: at);
  }

  /// Loads history until [eventId] is visible, then scrolls to and highlights
  /// it. Bounded: a very old result stops after [maxRounds] of backfill rather
  /// than paging the whole conversation on one tap.
  Future<void> _jumpTo(String eventId, {int maxRounds = 40}) async {
    if (!await loadUntil(eventId, maxRounds: maxRounds)) return;
    showEvent(eventId);
  }

  @override
  void onScrolled() {
    super.onScrolled();
    _placeUnreadLine();
  }

  /// Decides [_unreadLineAbove] from what the last frame drew.
  void _placeUnreadLine() {
    final line = _unreadLine;
    if (line == null || _unreadLineSeen || widget.preview) return;
    if (!threadScroll.hasClients) return;
    if (!_mayLoadUnreadLine(line) && _unreadLineReached(line)) {
      _unreadLineSeen = true;
    }
    _unreadLineAbove.value =
        !_unreadLineSeen &&
        (line.oldestUnread != null || _mayLoadUnreadLine(line)) &&
        // Less than a screen of messages has nowhere to go.
        threadScroll.position.maxScrollExtent > 0;
  }

  bool _mayLoadUnreadLine(UnreadLine line) =>
      line.isFurtherBack && (_timeline?.hasMoreHistory ?? false);

  /// Whether the line, or the first message where all there is is new, is on
  /// screen or below it.
  bool _unreadLineReached(UnreadLine line) {
    final target = line.oldestUnread;
    if (target == null) return false;
    final context =
        _unreadLineKey.currentContext ?? messageKeys[target]?.currentContext;
    final drawn = context?.findRenderObject();
    if (context != null && drawn is RenderBox && drawn.attached) {
      final list = threadScroll.position.context.storageContext
          .findRenderObject();
      if (list is! RenderBox) return false;
      final top = drawn.localToGlobal(Offset.zero, ancestor: list).dy;
      return top >= ChatInsets.of(context).top;
    }
    // Not built: a jump back in time may have passed it.
    final at = drawnMessages.indexWhere((m) => m.eventId == target);
    return at >= 0 &&
        drawnMessages
            .skip(at + 1)
            .any((m) => messageKeys[m.eventId]?.currentContext != null);
  }

  /// Scrolls up to the line, loading what is missing up to it.
  Future<void> _jumpToUnread() async {
    final timeline = _timeline;
    final line = _unreadLine;
    if (timeline == null || line == null) return;
    bool gone() => !mounted || !identical(timeline, _timeline);
    var rounds = 0;
    while (_mayLoadUnreadLine(line) && rounds++ < 40) {
      final next = await _olderPage(timeline);
      if (gone() || next == null) return;
      setState(() => _view = next);
      _indexNewMessages(next.messages);
      // The line is placed while the list is built.
      await WidgetsBinding.instance.endOfFrame;
      if (gone()) return;
    }
    // As far as a tap goes. A message that has not turned up by now is most
    // likely gone, and the button must not go on looking for it.
    if (_mayLoadUnreadLine(line)) line.giveUp();
    // Without a line, all there is is new: its first message, then.
    final target = line.eventId ?? line.oldestUnread;
    // Still further back after all that: the button stays, to go on.
    if (!_mayLoadUnreadLine(line)) {
      _unreadLineSeen = true;
      _unreadLineAbove.value = false;
    }
    if (target != null) showEvent(target, at: _unreadLineKey);
  }

  /// Backfills until [eventId] is among the loaded messages, and says whether
  /// it got there.
  @override
  Future<bool> loadUntil(String eventId, {int maxRounds = 40}) async {
    final timeline = _timeline;
    if (timeline == null) return false;

    var rounds = 0;
    while (!_view.messages.any((m) => m.eventId == eventId) &&
        timeline.hasMoreHistory &&
        rounds++ < maxRounds) {
      final next = await _olderPage(timeline);
      if (!mounted || !identical(timeline, _timeline)) return false;
      if (next == null) break;
      setState(() => _view = next);
      _indexNewMessages(next.messages);
    }
    return mounted &&
        identical(timeline, _timeline) &&
        _view.messages.any((m) => m.eventId == eventId);
  }

  @override
  Future<bool> loadBackTo(DateTime day) async {
    final timeline = _timeline;
    if (timeline == null) return false;
    var rounds = 0;
    while (!reachesBefore(_view.messages, day) &&
        timeline.hasMoreHistory &&
        rounds++ < 200) {
      final next = await _olderPage(timeline);
      if (!mounted || !identical(timeline, _timeline)) return false;
      if (next == null) break;
      setState(() => _view = next);
      _indexNewMessages(next.messages);
    }
    return true;
  }

  /// This conversation's rows of the shared search index, keyword side only.
  ///
  /// Keywords alone, because stepping through a conversation is a find, not a
  /// recommendation: a semantic neighbour holding none of the typed words
  /// would be highlighted with nothing in it to explain why.
  ///
  /// Filed under the conversation's id, and also under each leg's room id —
  /// which is what a row written before the person was merged is still filed
  /// under until the timeline next passes over it.
  @override
  Future<List<SearchResult>> searchIndexed(String query) async {
    final chat = _inboxChat();
    final SearchEngine engine;
    try {
      engine = ref.read(searchEngineProvider);
    } on Object {
      // No stores opened — a test, or the demo — and so no index. The loaded
      // messages are still searched.
      return const [];
    }
    try {
      return await engine.search(
        SearchQuery(
          text: query,
          mode: SearchMode.keyword,
          chatIds: {
            _chatId,
            widget.chatId,
            ...?chat?.sources.map((s) => s.roomId),
          },
          limit: 500,
        ),
      );
    } on Object catch (error) {
      debugPrint('weft: in-chat search failed: $error');
      return const [];
    }
  }

  /// The next page for a jump back, or null when it does not come, which the
  /// top of the list then says.
  Future<MergedTimelineView?> _olderPage(MergedTimeline timeline) async {
    try {
      return await timeline.loadMoreUntilVisibleGrowth(
        stop: () => !mounted || !identical(timeline, _timeline),
      );
    } on Object catch (error) {
      debugPrint('weft: no older messages: ${error.runtimeType}');
      if (mounted && identical(timeline, _timeline)) {
        setState(() {
          _view = timeline.view();
          _historyFailed = true;
          _historyFailedAt = DateTime.now();
        });
      }
      return null;
    }
  }

  DateTime _lastLoadOlderAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Whether the last page of history did not come, and when. Scrolling asks
  /// again after a while; the button does at once.
  bool _historyFailed = false;

  /// Whether the user pressed for the page being loaded, or for the next.
  bool _askedFor = false;

  /// Whether that is after the last page did not come.
  bool _retrying = false;
  DateTime _historyFailedAt = DateTime.fromMillisecondsSinceEpoch(0);
  static const _historyRetryAfter = Duration(seconds: 10);

  /// How many messages one scroll goes back through for the next photo.
  static const _lensReach = 300;

  /// Whether a thread's root is shown, above which there is nothing, whatever
  /// the room still has.
  bool get _threadBegun =>
      widget.threadRootId != null &&
      _view.messages.any((m) => m.eventId == widget.threadRootId);

  /// How much of [view] the list has a row for: what is loaded but folded
  /// away, hidden or left out by the lens is nothing to somebody who asked
  /// for older messages.
  int _rowsOf(MergedTimelineView view) {
    final chat = _inboxChat();
    final root = widget.threadRootId;
    final threaded = chat?.networks.any(networkSupportsThreads) ?? false;
    final isGroup = chat?.isGroup ?? true;
    return _lens.lens
        .of(
          withoutHidden(
            [
              for (final m in view.messages)
                if ((isGroup || !m.isMembershipChange) &&
                    (root == null
                        ? !threaded || m.threadRootId == null
                        : m.eventId == root || m.threadRootId == root))
                  m,
            ],
            hidden: ref.read(hiddenMessagesProvider),
            hideDeleted: ref.read(hideDeletedMessagesProvider),
          ),
        )
        .length;
  }

  /// Loads older messages until one more is shown or there are none.
  ///
  /// [asked] when the user pressed for it, which also tries the rooms again
  /// that gave nothing.
  @override
  Future<void> loadOlder({bool asked = false}) async {
    final timeline = _timeline;
    if (asked && _loading) {
      // A page is on its way by itself; this is for when it is there.
      if (!_askedFor) setState(() => _askedFor = true);
      return;
    }
    if (timeline == null || _loading || _threadBegun) return;
    if (!asked &&
        _historyFailed &&
        DateTime.now().difference(_historyFailedAt) < _historyRetryAfter) {
      return;
    }
    if (!timeline.hasMoreHistory && !(asked && timeline.incomplete)) {
      // Another reader of this timeline got to the end first.
      final now = timeline.view();
      if (now.hasMoreHistory != _view.hasMoreHistory ||
          now.messages.length != _view.messages.length) {
        setState(() => _view = now);
      }
      return;
    }
    _lastLoadOlderAt = DateTime.now();
    final before = _rowsOf(_view);
    final loaded = _view.messages.length;
    bool gone() => !mounted || !identical(timeline, _timeline);
    setState(() {
      _loadingFor = timeline;
      _retrying = asked && _historyFailed;
      _historyFailed = false;
      _askedFor = asked;
    });
    var failed = false;
    try {
      var retry = asked;
      do {
        final next = await timeline.loadMoreUntilVisibleGrowth(
          retry: retry,
          stop: gone,
        );
        if (gone()) break;
        final grown = next.messages.length > _view.messages.length;
        if (asked) holdReader();
        setState(() => _view = next);
        _indexNewMessages(next.messages);
        // Nothing more although there should be: not for ever.
        if (!grown && !retry) break;
        retry = false;
        // Photos can be years apart. Somebody scrolling through them has not
        // asked for the whole chat; the button goes on to the next one.
        if (!asked &&
            _lens.lens != ChatLens.all &&
            _view.messages.length - loaded >= _lensReach) {
          break;
        }
      } while (_view.hasMoreHistory && _rowsOf(_view) <= before);
    } on Object catch (error) {
      // The kind only: the text can quote a room.
      debugPrint('weft: no older messages: ${error.runtimeType}');
      failed = true;
    } finally {
      // Let go of even when the pane moved on while the page was in flight:
      // coming back to that conversation would find it loading for ever.
      if (identical(_loadingFor, timeline)) _loadingFor = null;
    }
    if (gone()) return;
    final again = !asked && _askedFor;
    if (asked) holdReader();
    setState(() {
      _view = timeline.view();
      _historyFailed = failed;
      if (failed) _historyFailedAt = DateTime.now();
      _askedFor = false;
    });
    // A chat opened before anything of it was loaded: its first page was there
    // when it was marked read, and is not an arrival.
    _readTo ??= _newestFromOthers;
    if (again) return loadOlder(asked: true);
    // Still short of a screen above, so ask again.
    if (!failed && _rowsOf(_view) != before) {
      _toppingUp.value = _view.hasMoreHistory;
      _topUpHistory();
    }
  }

  /// [loadOlder], from a scroll notification.
  ///
  /// Most of those come from a gesture or an animation tick, between frames,
  /// but not all: when the list's extent changes under the reader — a page
  /// landing, an estimate corrected, the window resized — the scroll that
  /// settles it starts inside layout, and a `setState` there is a build
  /// scheduled mid-frame. Then the page is asked for once the frame is done.
  void _loadOlderSoon() {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      loadOlder();
      return;
    }
    // Stamped now, so the notifications still to come in this frame do not
    // queue a callback each.
    _lastLoadOlderAt = DateTime.now();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) loadOlder();
    });
  }

  /// How far above what is showing the next page is asked for, in screens:
  /// enough that it is there before a steady scroll is.
  static const _historyAhead = 2;

  /// Whether [scroll] brought the reader near the oldest message loaded.
  bool _nearsHistory(ScrollNotification scroll) {
    // Only the thread's own scrolling counts; a code block or an album
    // scrolled sideways inside a bubble is not the reader heading for older
    // messages.
    if (scroll.depth != 0 || _loading) return false;
    final position = scroll.metrics;
    // Reversed list: "extent after" is older history.
    if (position.extentAfter >= position.viewportDimension * _historyAhead) {
      return false;
    }
    // Scroll notifications arrive per frame, and asking again the instant the
    // last page landed kept the list growing, and rebuilding, for as long as
    // the reader sat near the old end. But where the scroll comes to rest is
    // always asked: a fling that ended at the top right after a page would
    // otherwise stay there, with nothing left to scroll.
    return scroll is ScrollEndNotification ||
        DateTime.now().difference(_lastLoadOlderAt) >
            const Duration(milliseconds: 300);
  }

  /// Loads older history until about a screen of it sits above what is
  /// showing, and no further.
  ///
  /// Asked after layout, because only then is it known how much the loaded
  /// messages cover. The scroll listener keeps the same margin as the reader
  /// moves up; this is what fills it when nothing has scrolled — on opening,
  /// and after a page that fell short.
  void _topUpHistory() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _toppingUp.value = false;
      if (!threadScroll.hasClients) return;
      // A few photos never fill the screen, and would load the whole chat.
      if (_lens.lens != ChatLens.all) return;
      final position = threadScroll.position;
      if (!position.hasContentDimensions) return;
      if (position.extentAfter < position.viewportDimension) {
        unawaited(loadOlder());
      }
    });
  }

  /// A page landed, and whether it was enough is known after the next layout.
  /// Until then the top goes on saying that it loads: the button would flash
  /// up for a frame between any two pages.
  final _toppingUp = ValueNotifier<bool>(false);

  /// Indexes only messages not seen before, and after the frame so the write
  /// never lands in the middle of a scroll.
  void _indexNewMessages(List<WeftMessage> messages) {
    final fresh = messages
        .where((m) => !_indexed.contains(_indexKey(m)))
        .toList(growable: false);
    if (fresh.isEmpty) return;

    for (final m in fresh) {
      _indexed.add(_indexKey(m));
    }
    // Taken now rather than when the write runs: by then the pane may show
    // another conversation, and these rows are this one's.
    final chatId = _chatId;

    // Older pages scrolled into view were never indexed either; anything in
    // them already past a self-deleting chat's window goes now rather than on
    // the next visit. Free for a chat with no policy.
    final sweep = ref
        .read(retentionSweeperProvider)
        ?.sweepChat(chatId, loaded: fresh);
    if (sweep != null) unawaited(sweep);

    // Auto-transcription rides the same "something new is on screen" moment.
    // The service applies its own gates — the setting, a configured or local
    // model, a per-call cap, and in-flight/failed bookkeeping — so this call
    // is cheap when there is nothing to do. It had never been wired: the
    // setting, the cap and the plumbing all existed, and nothing ever called
    // it, which read as "automatic transcription stopped working".
    unawaited(
      ref
          .read(transcriptionServiceProvider)
          .autoTranscribe(
            messages.take(12).toList(growable: false),
            onEach: () {
              if (mounted) setState(() {});
            },
          )
          .catchError((Object error) {
            debugPrint('weft: auto-transcribe pass failed: $error');
          }),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final title = ref
          .read(chatsProvider)
          .value
          ?.where((c) => c.id == chatId)
          .firstOrNull
          ?.title;
      ref
          .read(chatRepositoryProvider)
          .indexMessages(chatId, fresh, chatTitle: title ?? '');
    });
  }

  /// What [_indexed] remembers a message by. A redaction is a change the
  /// index has to hear about — it takes the row out — so it counts as new.
  static String _indexKey(WeftMessage m) =>
      m.redacted ? '${m.eventId}#redacted' : m.eventId;

  /// Re-reads the timeline after something changed underneath it.
  ///
  /// A reaction, an edit and a redaction are all timeline events, and the
  /// sources re-derive their messages when the timeline they wrap moves — but
  /// nothing in this view was listening, so until now the model held a reaction
  /// the screen did not show. That is the worst of the failure modes available
  /// here, because nothing looks broken.
  ///
  /// Called after every relation action rather than on a subscription: the
  /// action is the moment the user is looking, and a `MergedTimeline` has no
  /// change stream of its own to listen to.
  void _refresh() {
    final timeline = _timeline;
    if (timeline == null || !mounted) return;
    setState(() => _view = timeline.view());
  }

  /// Runs a repository action, reporting a refusal rather than throwing it.
  ///
  /// Every relation action can fail for a reason the user can do nothing about
  /// — the target event has aged out of the room's history, the homeserver said
  /// no — and an unhandled exception out of a tap handler takes the whole
  /// timeline with it. Deliberately [Object]: `react` and friends throw
  /// [StateError], but the transport below them can fail with an Error.
  /// Whether [action] went through.
  Future<bool> _run(Future<void> Function() action) async {
    final failed = context.l10n.chatActionFailed;
    try {
      await action();
    } on SmsSendRefused catch (error) {
      if (!mounted) return false;
      showMessage(switch (error.refusal) {
        SmsRefusal.notStored => context.l10n.smsNotStored,
        SmsRefusal.needsPhonePermission => context.l10n.smsNeedsPhonePermission,
        SmsRefusal.other => failed,
      });
      return false;
    } on Object catch (error) {
      debugPrint('weft: message action failed: $error');
      showMessage(failed);
      return false;
    }
    _refresh();
    return true;
  }

  /// The loaded timeline split into room-level messages and the threads under
  /// them.
  ///
  /// Not cached beside [_view] alone, because it is a pure function of the
  /// view and the read markers and those move independently: a receipt
  /// arriving from another device changes what is unread without changing a
  /// single message, and a cache keyed on the view would go on claiming three
  /// new replies in a topic the user has read elsewhere. Kept per view *and*
  /// marker instead — every typing notice and tick rebuilds this screen, and
  /// regrouping the whole loaded history for each one was the part of the
  /// build that grew with every page scrolled through.
  ///
  /// Flattened outright for a conversation on a network with no thread concept.
  /// A Signal chat can still carry `m.thread` relations — a Matrix user in the
  /// room threaded a reply, and the bridge relayed the text without the
  /// relation ever meaning anything on Signal's side — and hiding those replies
  /// behind an indicator would put messages somewhere no participant on that
  /// network can reach.
  ThreadGrouping _threadGrouping(Chat chat) {
    final threaded = chat.networks.any(networkSupportsThreads);
    // Kept per receipt fingerprint rather than per read time: each thread has
    // a read point of its own — a topic read here or on another device by a
    // threaded receipt — and the fingerprint is what moves when any does.
    final receipts = _ownReceipts;
    final cached = _grouping;
    if (cached != null &&
        identical(cached.messages, _view.messages) &&
        cached.threaded == threaded &&
        cached.receipts == receipts) {
      return cached.grouping;
    }
    final repository = ref.read(chatRepositoryProvider);
    final grouping = threaded
        ? groupThreads(
            messages: _view.messages,
            readUpToFor: (root) =>
                repository.threadReadAtOf(_chatId, root.roomId, root.eventId),
          )
        : ThreadGrouping.flatten(_view.messages);
    _grouping = (
      messages: _view.messages,
      threaded: threaded,
      receipts: receipts,
      grouping: grouping,
    );
    return grouping;
  }

  ({
    List<WeftMessage> messages,
    bool threaded,
    int receipts,
    ThreadGrouping grouping,
  })?
  _grouping;

  /// [messages] less the ones the user hid for themselves and, when they
  /// asked for it, the deleted ones. Kept while neither the list nor the
  /// choice changes, so the row index after it keeps its cache too.
  List<WeftMessage> _shown(
    List<WeftMessage> messages, {
    required bool isGroup,
  }) {
    final hidden = ref.watch(hiddenMessagesProvider);
    final hideDeleted = ref.watch(hideDeletedMessagesProvider);
    final cached = _shownCache;
    if (cached != null &&
        identical(cached.messages, messages) &&
        identical(cached.hidden, hidden) &&
        cached.hideDeleted == hideDeleted &&
        cached.isGroup == isGroup) {
      return cached.shown;
    }
    final shown = withoutHidden(
      // Who joined and left is news in a group. In a one-to-one chat it is
      // the bridge setting the room up, and nobody's business.
      isGroup
          ? messages
          : messages.where((m) => !m.isMembershipChange).toList(),
      hidden: hidden,
      hideDeleted: hideDeleted,
    );
    _shownCache = (
      messages: messages,
      hidden: hidden,
      hideDeleted: hideDeleted,
      isGroup: isGroup,
      shown: shown,
    );
    return shown;
  }

  ({
    List<WeftMessage> messages,
    Set<String> hidden,
    bool hideDeleted,
    bool isGroup,
    List<WeftMessage> shown,
  })?
  _shownCache;

  /// The runs of membership lines in [visible], kept for as long as
  /// [visible] is the list drawn.
  MembershipLayout _membershipsFor(List<WeftMessage> visible) {
    final cached = _memberships;
    if (cached != null && identical(cached.visible, visible)) {
      return cached.layout;
    }
    final layout = membershipLayout(visible);
    _memberships = (visible: visible, layout: layout);
    return layout;
  }

  ({List<WeftMessage> visible, MembershipLayout layout})? _memberships;

  /// The albums in [visible], kept for as long as [visible] is the list drawn.
  GalleryLayout _galleriesFor(
    List<WeftMessage> visible,
    ThreadGrouping grouping,
  ) {
    final cached = _galleries;
    if (cached != null &&
        identical(cached.visible, visible) &&
        identical(cached.grouping, grouping)) {
      return cached.layout;
    }
    final rootId = widget.threadRootId;
    final layout = galleryLayout(
      visible,
      standsAlone: (m) => rootId == null && grouping.threadFor(m) != null,
    );
    _galleries = (visible: visible, grouping: grouping, layout: layout);
    return layout;
  }

  ({List<WeftMessage> visible, ThreadGrouping grouping, GalleryLayout layout})?
  _galleries;

  /// The runs of deleted messages in [visible], each drawn as one line, kept
  /// for as long as [visible] is the list drawn.
  DeletedRunLayout _deletedRunsFor(
    List<WeftMessage> visible,
    ThreadGrouping grouping,
  ) {
    final cached = _deletedRuns;
    if (cached != null &&
        identical(cached.visible, visible) &&
        identical(cached.grouping, grouping)) {
      return cached.layout;
    }
    final rootId = widget.threadRootId;
    final layout = deletedRunLayout(
      visible,
      standsAlone: (m) => rootId == null && grouping.threadFor(m) != null,
    );
    _deletedRuns = (visible: visible, grouping: grouping, layout: layout);
    return layout;
  }

  ({
    List<WeftMessage> visible,
    ThreadGrouping grouping,
    DeletedRunLayout layout,
  })?
  _deletedRuns;

  /// Whether [message] quotes an event outside this conversation: a reply to
  /// a story, whose preview the mapper read from the reply itself.
  static bool _quotesElsewhere(WeftMessage message) {
    final room = message.replyPreview?.roomId;
    return room != null && room != message.roomId;
  }

  /// The bridge of the message [message] quotes, when Weft has no network
  /// for it.
  BridgeIdentity? _quotedBridge(Chat chat, WeftMessage message) {
    final preview = _replyPreviewFor(message);
    final network = preview?.network;
    return network == null
        ? null
        : chat.entryFor(network, roomId: preview!.roomId).bridge;
  }

  /// The reply chip's target, resolved across every loaded leg.
  ///
  /// [WeftMessage.replyPreview] is filled by the mapper only for a target in
  /// the reply's *own* room, and a null there means "unresolved", not "not a
  /// reply". In a merged conversation the answer may well be on another leg, so
  /// this is where the whole merged candidate set is searched — and where an
  /// unpaginated target finally becomes a stub rather than nothing.
  ReplyPreview? _replyPreviewFor(WeftMessage message) {
    final targetId = message.replyToEventId;
    if (targetId == null) return null;
    final resolved = message.replyPreview;
    if (resolved != null) return resolved;
    // Looked up rather than searched for. A reply whose target is not loaded
    // is the common unresolved case — someone answering last week's message —
    // and finding that out meant reading the whole loaded history, for every
    // such bubble, every time it was built.
    final target = _loaded.byEventId[targetId.trim()];
    return resolveReplyTarget(
      replyToEventId: targetId,
      loaded: target == null ? const [] : [target],
    );
  }

  /// The loaded messages, indexed. Rebuilt when [_view] is replaced and not
  /// before: the list is immutable, so its identity is its version.
  _LoadedIndex get _loaded {
    final cached = _loadedIndex;
    if (cached != null && identical(cached.messages, _view.messages)) {
      return cached;
    }
    return _loadedIndex = _LoadedIndex(_view.messages);
  }

  _LoadedIndex? _loadedIndex;

  /// Where each message sits in the list being drawn, for the list's
  /// `findChildIndexCallback`. Rebuilt when that list is replaced, which in
  /// the room is not every build: a typing notice or a tick rebuilds the
  /// screen and leaves the grouped messages alone.
  _RowIndex _rowIndexFor(List<WeftMessage> visible) {
    final cached = _rowIndex;
    if (cached != null && identical(cached.messages, visible)) return cached;
    return _rowIndex = _RowIndex(visible);
  }

  _RowIndex? _rowIndex;

  /// A sender id as a name, from whoever is already on screen.
  ///
  /// The reaction tally carries handles, not display names, and there is no
  /// per-user lookup on the repository. The loaded timeline is the cheapest
  /// honest source: anybody whose reaction is visible has almost always spoken
  /// in the conversation too. An id nobody has spoken under is shown as itself
  /// rather than as an invented name. The user is "You", as in a reply quote.
  ///
  /// A merged contact is called what the user calls them, whether or not they
  /// have written here.
  String _nameFor(String senderId) {
    final person = ref.read(chatRepositoryProvider).peopleLookup(senderId);
    if (person != null) return person.name;
    for (final message in _view.messages) {
      if (message.senderId != senderId) continue;
      if (message.isOwn) return context.l10n.commonYou;
      if (message.senderName.isNotEmpty) return message.senderName;
    }
    return senderId;
  }

  Future<void> _openActions(WeftMessage message, {Offset? at}) async {
    // Read before the menu opens, not after it closes: the menu takes the
    // focus, and a `SelectableRegion` that loses focus while the app is in
    // the foreground clears its selection — so by the time Copy is chosen
    // there is nothing left to read, and the whole bubble went out instead.
    final selected = threadSelection?.plainText.trim() ?? '';
    final canOpenInWindow =
        ref.read(mediaWindowsProvider).supported && opensInWindow(message);
    final stickers = ref.read(stickerPacksProvider);
    final packsOffered =
        message.kind == MessageKind.sticker &&
        (stickers?.offeredBy(message.roomId).any((p) => !p.enabled) ?? false);
    final chat = _currentChat();
    final canReply = chat == null || !isStatusBroadcastChat(chat);
    final link = messageLinkFor(
      message,
      ownUserId: ref.read(ownUserIdProvider),
    );
    // Known already, because the missing picture looked for it.
    final messenger =
        ref
                .read(mediaRecoveryProvider)[MediaRecovery.keyOf(message)]
                ?.settled ??
            false
        ? ref.read(messengerRouteProvider(messengerRouteKeyOf(message))).value
        : null;
    final choice = context.hasPointer && at != null
        ? await showDesktopMessageMenu(
            context,
            position: at,
            message: message,
            canTranscribe:
                message.canTranscribe &&
                !ref.read(transcriptionServiceProvider).excludes(message),
            hasTranscript: message.transcript != null,
            homeAssistant: ref.read(homeAssistantProvider) != null,
            quickReactions: quickReactionsWith(
              ref.read(reactionRecentsProvider),
            ),
            canTranslate:
                ref.read(autoReplyEndpointProvider) != null &&
                !ref.read(
                  aiFeatureSwitchedOffProvider(AiFeatureSwitch.translation),
                ),
            isSaved: ref
                .read(savedMessageIdsProvider)
                .contains(message.eventId),
            canOpenInWindow: canOpenInWindow,
            stickers: stickers != null,
            stickerPacksOffered: packsOffered,
            canReply: canReply,
            canCopyLink: link != null,
            messenger: messenger,
          )
        : await showMessageActionsSheet(
            context,
            message: message,
            sendFailure: message.deliveryState == DeliveryState.failed
                ? (ref.read(sendFailuresProvider).value?[message.eventId])
                : null,
            canTranscribe:
                message.canTranscribe &&
                !ref.read(transcriptionServiceProvider).excludes(message),
            hasTranscript: message.transcript != null,
            homeAssistant: ref.read(homeAssistantProvider) != null,
            quickReactions: quickReactionsWith(
              ref.read(reactionRecentsProvider),
            ),
            canTranslate:
                ref.read(autoReplyEndpointProvider) != null &&
                !ref.read(
                  aiFeatureSwitchedOffProvider(AiFeatureSwitch.translation),
                ),
            isSaved: ref
                .read(savedMessageIdsProvider)
                .contains(message.eventId),
            canOpenInWindow: canOpenInWindow,
            stickers: stickers != null,
            stickerPacksOffered: packsOffered,
            canReply: canReply,
            canCopyLink: link != null,
            messenger: messenger,
          );
    if (choice == null || !mounted) return;

    switch (choice.action) {
      case MessageAction.reply:
        enterComposerContext(ComposerContext.reply(message));
      case MessageAction.edit:
        _startEdit(message);
      case MessageAction.react:
        await _react(message, choice.emoji!);
      case MessageAction.moreReactions:
        await pickReaction(message);
      case MessageAction.copy:
        // The selection first, when there is one. Right-clicking a phrase you
        // have just dragged across and choosing Copy means that phrase; the
        // whole message is what Copy means when nothing is selected, which on
        // a phone is always.
        await copySelectionOr(message, selected: selected);
      case MessageAction.selectText:
        await selectText(message);
      case MessageAction.translate:
        await _translate(message);
      case MessageAction.copyLink:
        final copied = context.l10n.chatCopiedToClipboard;
        await Clipboard.setData(ClipboardData(text: link!));
        showMessage(copied);
      case MessageAction.retrySend:
        await _run(
          () => ref
              .read(chatRepositoryProvider)
              .retryFailedSend(message.roomId, message.eventId),
        );
      case MessageAction.discardSend:
        await _run(
          () => ref
              .read(chatRepositoryProvider)
              .discardFailedSend(message.roomId, message.eventId),
        );
      case MessageAction.editInvite:
        await _editInvite(message);
      case MessageAction.forward:
        await _forward(message);
      case MessageAction.toggleSaved:
        _toggleSaved(message);
      case MessageAction.delete:
        await deleteMessage(message);
      case MessageAction.hideForMe:
        _hideForMe(message);
      case MessageAction.transcribe:
        await _transcribe(message);
      case MessageAction.retranscribe:
        await _retranscribe(message);
      case MessageAction.editHistory:
        if (mounted) await showEditHistorySheet(context, message: message);
      case MessageAction.remind:
        await _remindLater(message);
      case MessageAction.markUnreadFrom:
        await _markUnreadFrom(message);
      case MessageAction.sendToHomeAssistant:
        await _sendToHomeAssistant(message);
      case MessageAction.openInWindow:
        if (mounted) await openMediaWindow(context, ref, message, owner: this);
      case MessageAction.openInMessenger:
        if (mounted && messenger != null) {
          await openInMessenger(context, ref, messenger);
        }
      case MessageAction.saveSticker:
        await _saveSticker(message);
      case MessageAction.addStickerPack:
        if (mounted) await showRoomStickerPacksSheet(context, message.roomId);
    }
  }

  Future<void> _sendToHomeAssistant(WeftMessage message) async {
    final l10n = context.l10n;
    final client = ref.read(homeAssistantProvider);
    if (client == null) return;
    try {
      await client.fireMessageEvent({
        'sender': message.senderName,
        'sender_id': message.senderId,
        'network': message.network.id,
        'chat_id': _chatId,
        'body': messageDocument(message).plainText,
        'timestamp': message.timestamp.toIso8601String(),
      });
      showMessage(l10n.chatSentToHomeAssistant);
    } on Object catch (error) {
      showMessage(l10n.chatHomeAssistantRefused('$error'));
    }
  }

  /// Translates [message] with the user's own model, into the language they
  /// last translated into — or the app's, the first time.
  Future<void> _translate(WeftMessage message) async {
    final endpoint = ref.read(autoReplyEndpointProvider);
    if (endpoint == null) return;
    final settings = ref.read(storesProvider).settings;
    final revision = ref.read(settingsRevisionProvider.notifier);
    final text = messageWords(message) ?? message.body;
    await showTranslationSheet(
      context,
      text: text,
      language:
          settings.getString(WeftSettings.translateLanguage) ??
          defaultTranslationLanguage(
            Localizations.localeOf(context).languageCode,
          ),
      translate: (language) {
        ref.read(usageStatsProvider).aiUsed(AiUsage.translate);
        return translateMessage(
          baseUrl: endpoint.baseUrl,
          model: endpoint.model,
          apiKey: endpoint.apiKey,
          text: text,
          language: language,
        );
      },
      onLanguage: (language) {
        settings.setString(WeftSettings.translateLanguage, language);
        revision.bump();
      },
    );
  }

  /// Takes [message] out of this account's view and offers it back.
  ///
  /// No confirmation, unlike a deletion: nothing leaves the device but the
  /// sealed sync of the choice itself, and the undo is right there.
  void _hideForMe(WeftMessage message) {
    final l10n = context.l10n;
    final settings = ref.read(storesProvider).settings;
    final revision = ref.read(settingsRevisionProvider.notifier);
    setMessageHidden(settings, message, hidden: true);
    revision.bump();
    showWeftMessage(
      context,
      l10n.chatMessageHidden,
      action: SnackBarAction(
        label: l10n.chatMessageHiddenUndo,
        onPressed: () {
          setMessageHidden(settings, message, hidden: false);
          revision.bump();
        },
      ),
    );
  }

  /// Puts [message] on the saved list, or takes it off, with an undo.
  void _toggleSaved(WeftMessage message) {
    final l10n = context.l10n;
    final settings = ref.read(storesProvider).settings;
    final revision = ref.read(settingsRevisionProvider.notifier);
    final wasSaved = ref
        .read(savedMessageIdsProvider)
        .contains(message.eventId);
    final words = messageDocument(message).plainText.trim();
    final saved = SavedMessage.of(
      message,
      chatId: _chatId,
      text: words.isNotEmpty ? words : (message.transcript ?? message.body),
    );
    setMessageSaved(settings, saved, isSaved: !wasSaved);
    revision.bump();
    showWeftMessage(
      context,
      wasSaved ? l10n.savedMessagesRemoved : l10n.chatMessageSaved,
      action: SnackBarAction(
        label: l10n.chatMessageSavedUndo,
        onPressed: () {
          setMessageSaved(settings, saved, isSaved: wasSaved);
          revision.bump();
        },
      ),
    );
  }

  /// Flags the conversation unread from [message] on, the way it would be if
  /// the user had stopped reading there. Staying in the chat does not undo
  /// it: only opening the conversation again marks it read.
  Future<void> _markUnreadFrom(WeftMessage message) async {
    final l10n = context.l10n;
    final plan = unreadFromPlan(_view.messages, message);
    _keepUnread = true;
    try {
      await ref
          .read(chatRepositoryProvider)
          .markUnreadFrom(
            _chatId,
            message.roomId,
            message.eventId,
            before: plan.before,
            count: plan.count,
          );
    } on Object catch (error) {
      _keepUnread = false;
      debugPrint('weft: mark unread from a message failed: $error');
      if (mounted) showMessage(l10n.chatActionFailed);
      return;
    }
    if (mounted) showMessage(l10n.chatMarkedUnreadFrom);
  }

  /// "Remind me": a handful of natural offsets, then the OS carries it.
  Future<void> _remindLater(WeftMessage message) async {
    final now = DateTime.now();
    final tonight = DateTime(now.year, now.month, now.day, 19);
    final tomorrow = DateTime(now.year, now.month, now.day + 1, 9);
    final l10n = context.l10n;
    final choice = await showWeftPanel<DateTime>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.schedule_rounded),
              title: Text(context.l10n.chatRemindInOneHour),
              onTap: () =>
                  Navigator.of(context).pop(now.add(const Duration(hours: 1))),
            ),
            if (tonight.isAfter(now))
              ListTile(
                leading: const Icon(Icons.nights_stay_outlined),
                title: Text(context.l10n.chatRemindThisEvening),
                onTap: () => Navigator.of(context).pop(tonight),
              ),
            ListTile(
              leading: const Icon(Icons.wb_sunny_outlined),
              title: Text(context.l10n.chatRemindTomorrowMorning),
              onTap: () => Navigator.of(context).pop(tomorrow),
            ),
            ListTile(
              leading: const Icon(Icons.edit_calendar_rounded),
              title: Text(context.l10n.chatRemindPickTime),
              onTap: () async {
                final navigator = Navigator.of(context);
                final when = await pickFutureDateTime(context, from: now);
                navigator.pop(when);
              },
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;

    final preview = messageDocument(message).plainText;
    await ref
        .read(reminderListProvider.notifier)
        .add(
          PendingReminder(
            chatId: _chatId,
            chatTitle:
                ref
                    .read(chatsProvider)
                    .value
                    ?.where((c) => c.id == _chatId)
                    .firstOrNull
                    ?.title ??
                '',
            title: l10n.chatReminderTitle(
              message.isOwn ? l10n.chatReminderSelf : message.senderName,
            ),
            body: preview.length > 120
                ? '${preview.substring(0, 117)}…'
                : preview,
            dueAtMs: choice.millisecondsSinceEpoch,
          ),
        );
    if (mounted) {
      showMessage(
        l10n.chatWillRemindAt(DateFormat.MMMEd().addClock().format(choice)),
      );
    }
  }

  /// Whether [message] is one the reader may rewrite: their own words, still
  /// there. The network is asked separately, by [editMessage], so that a key
  /// pressed on an SMS can say why nothing happened.
  @override
  bool canEdit(WeftMessage message) =>
      message.isOwn && message.kind == MessageKind.text && !message.redacted;

  @override
  bool canDelete(WeftMessage message) => message.isOwn && !message.redacted;

  /// The reader's newest message that [canEdit] — what ↑ in an empty
  /// composer rewrites. One still sending or that failed is skipped: there is
  /// nothing on the server yet to replace.
  WeftMessage? _lastEditable() {
    for (final message in _view.messages) {
      if (!message.isOwn) continue;
      if (message.deliveryState == DeliveryState.sending ||
          message.deliveryState == DeliveryState.failed) {
        continue;
      }
      return canEdit(message) ? message : null;
    }
    return null;
  }

  /// [_startEdit] from the keyboard, or a line saying the network cannot.
  @override
  void editMessage(WeftMessage message) {
    if (!message.network.supportsEdits) {
      showMessage(context.l10n.chatEditUnsupported(message.network.label));
      return;
    }
    _startEdit(message);
  }

  void _startEdit(WeftMessage message) {
    // The fallback goes: an edit of a reply must not put the quoted context
    // back into the words the user is about to re-send.
    // The body as typed, with any spoiler's words put back between its bars.
    composer.text = editableMessageText(
      body: message.body,
      formattedBody: message.formattedBody,
    );
    composer.selection = TextSelection.collapsed(offset: composer.text.length);
    enterComposerContext(ComposerContext.edit(message));
    _linkPreview.startEdit(message, composer.text);
  }

  /// Where a link typed in the composer would be looked up, or null when it
  /// may not be: no chat, a repository that cannot send a preview, an SMS
  /// leg, or a gate that is closed for this network or this room.
  ///
  /// The network and the room are the ones the message lands in: the edited
  /// or quoted message's own when there is one, the chip's otherwise. A room
  /// whose encryption cannot be told counts as encrypted — the gate fails
  /// closed, as it does everywhere else.
  ({ChatNetwork network, bool encrypted})? _composerPreviewScope() {
    final repository = ref.read(chatRepositoryProvider);
    if (repository is! LinkPreviewSender) return null;
    final chat = _currentChat();
    if (chat == null) return null;
    final message = composerContext?.message;
    final via = composerChat(chat, _replyNetwork).sendNetwork;
    final network = message?.network ?? via;
    if (network == null || network == ChatNetwork.sms) return null;
    bool encrypted;
    try {
      encrypted =
          message?.encrypted ??
          (repository as LinkPreviewSender).sendsEncrypted(_chatId, via: via);
    } on Object catch (_) {
      encrypted = true;
    }
    final allowed = ref
        .read(linkPreviewServiceProvider)
        .allows(network, encrypted: encrypted);
    return allowed ? (network: network, encrypted: encrypted) : null;
  }

  Future<LinkPreview?> _lookupComposerPreview(String url) async {
    final scope = _composerPreviewScope();
    if (scope == null) return null;
    return ref
        .read(linkPreviewServiceProvider)
        .previewFor(url, network: scope.network, encrypted: scope.encrypted);
  }

  /// What the composer held when a reply or an edit was begun.
  String _textAtContext = '';

  /// Puts the composer into [context] and the caret in it.
  ///
  /// The focus is the part that was missing, and it was missing invisibly:
  /// `autofocus` on the `TextField` is read once, when its focus node first
  /// attaches, and the composer is on screen long before anyone long-presses a
  /// bubble — so flipping the flag to true did nothing at all. Reply and edit
  /// are both "now type", and a mode you have to click into before you can
  /// type or press Escape is a mode with one way in and one way out.
  ///
  /// A reply also moves the chip to the quoted message's network: answering
  /// an earlier WhatsApp message in a chat whose last word came in on
  /// Mattermost belongs on WhatsApp. Inside a thread the root's room decides
  /// anyway, so nothing is held there.
  @override
  void enterComposerContext(ComposerContext context) {
    final chat = _currentChat();
    _textAtContext = composer.text;
    setState(() {
      composerContext = context;
      _replyNetwork =
          context.mode == ComposerMode.reply &&
              widget.threadRootId == null &&
              chat != null
          ? replyNetworkFor(chat, context.message)
          : null;
    });
    composerFocus.requestFocus();
  }

  Chat? _currentChat() {
    final chatId = _chatId;
    return ref
        .read(chatsProvider)
        .value
        ?.where((c) => c.id == chatId)
        .firstOrNull;
  }

  /// When the other side read [message] — set only on the newest own message,
  /// which is the one place a "Seen" line carries information rather than
  /// noise down the whole column.
  /// What the ticks under [message] should say.
  ///
  /// Matrix has no delivery receipts, only read ones, so the mapper can never
  /// produce [DeliveryState.read] — it stops at `delivered` the moment the
  /// server echoes the event. The receipts are right here though, and without
  /// folding them in the two ticks meant "not failed" and nothing else, which
  /// is not what anyone looks at them for.
  DeliveryState? _effectiveDelivery(
    WeftMessage message,
    Chat chat, {
    required bool receiptsEnabled,
  }) {
    if (!message.isOwn) return message.deliveryState;
    return resolveDeliveryState(
      reported: message.deliveryState,
      // The *message's* network, not the chat's. A merged conversation sends
      // over whichever leg last spoke, and an SMS message in a chat that also
      // has WhatsApp must not borrow WhatsApp's blue ticks.
      network: message.network,
      readerCount: _readersOf(message),
      peerCount: chat.peerCount,
      // Passed in rather than watched: this runs in the item builder, during
      // layout, after the build that would have kept the subscription alive.
      receiptsEnabled: receiptsEnabled,
    );
  }

  /// How many distinct peers' read receipts cover [message].
  ///
  /// Counted rather than answered as a boolean, because in a group the number
  /// is the whole question: blue ticks mean *everyone* has read it, and "at
  /// least one person did" is the thing that made the mark useless in the
  /// conversations it is most looked at.
  ///
  /// Scoped to the message's own room. A merged chat's other legs hold receipts
  /// from the same person under a different ghost id, and counting those would
  /// let one reader on three networks satisfy a group of three.
  int _readersOf(WeftMessage message) {
    final readers = <String>{};
    final loaded = _loaded;
    for (final marker in _peerMarkers) {
      if (marker.roomId != message.roomId) continue;
      if (marker.eventId == message.eventId) {
        readers.add(marker.userId);
        continue;
      }
      // The receipt names some other event; if that event sits at or after
      // ours in the same room, ours has been read on the way past.
      final receipted = loaded.inRoom(marker.roomId, marker.eventId);
      if (receipted != null &&
          !receipted.timestamp.isBefore(message.timestamp)) {
        readers.add(marker.userId);
      }
    }
    return readers.length;
  }

  /// The other side's read receipts, as of the last build.
  ///
  /// Read once per build rather than once per tick mark: the repository
  /// assembles the list from every member's receipt each time it is asked, and
  /// in a group every one of the user's own bubbles asked three times. A
  /// receipt that arrives later reaches the screen through [_syncRefresh],
  /// which rebuilds — and so re-reads this — when the receipts move.
  List<({String roomId, String userId, String eventId, DateTime at})>
  _peerMarkers = const [];

  DateTime? _seenAt(WeftMessage message) {
    if (!message.isOwn) return null;
    // The newest of the user's messages *on this screen*: in the room, the
    // newest one not folded into a thread. Taken from everything loaded, a
    // reply the user wrote in a thread took the line away from their last
    // message in the room, under a bubble the room does not show.
    if (_rowIndexFor(drawnMessages).newestOwnEventId != message.eventId) {
      return null;
    }
    final loaded = _loaded;
    for (final marker in _peerMarkers) {
      if (marker.roomId != message.roomId) continue;
      if (marker.eventId == message.eventId) return marker.at;
      // The receipt names some other event; if that event sits at or after
      // ours in the same room, ours has been read on the way.
      final receipted = loaded.inRoom(marker.roomId, marker.eventId);
      if (receipted != null &&
          !receipted.timestamp.isBefore(message.timestamp)) {
        return marker.at;
      }
    }
    return null;
  }

  static String _seenLabel(AppL10n l10n, DateTime at) {
    final now = DateTime.now();
    final sameDay =
        at.year == now.year && at.month == now.month && at.day == now.day;
    return sameDay
        ? l10n.chatSeenAtTime(clockFormat().format(at))
        : l10n.chatSeenOnDate(DateFormat.MMMEd().addClock().format(at));
  }

  Future<void> _addInviteToCalendar(WeftMessage message) async {
    final invite = message.calendarInvite;
    if (invite == null) return;
    await _saveInvite(invite);
  }

  /// Hands the invitation to a calendar app the user picks, whether or not
  /// the device calendar has it already.
  Future<void> _openInviteInApp(WeftMessage message, Rect? origin) async {
    final invite = message.calendarInvite;
    if (invite == null) return;
    final l10n = context.l10n;
    try {
      await ref.read(openInCalendarAppProvider)(
        title: invite.title,
        start: invite.start,
        end: invite.end,
        uid: invite.uid,
        chooserTitle: l10n.eventSheetOpenApp,
        origin: origin,
      );
    } on Object catch (error) {
      // The kind of failure only: the message may name the event's file.
      debugPrint('weft: calendar app not opened: ${error.runtimeType}');
      showMessage(l10n.chatCalendarOpenFailed);
    }
  }

  bool _inviteSaved(CalendarInvite? invite) =>
      invite != null &&
      (ref.read(inviteCalendarProvider)?.isSaved(invite.uid) ?? false);

  /// The line a bridged answer quotes: the invitation as it stands now.
  static String _bridgedLine(CalendarInvite invite) =>
      bridgedCalendarInviteLine(invite.title, invite.start, end: invite.end);

  /// Saves [invite] as a device event that follows it, or — where Sennit may
  /// not write the calendar itself — opens the system editor prefilled, as
  /// before there was a device calendar to write.
  Future<void> _saveInvite(CalendarInvite invite) async {
    final l10n = context.l10n;
    try {
      // A group linked to a calendar keeps its invitations there.
      final result = await ref
          .read(inviteCalendarProvider)
          ?.save(invite, calendarId: ref.read(calendarPinsProvider)[_chatId]);
      switch (result?.outcome) {
        case InviteSaveOutcome.created || InviteSaveOutcome.updated:
          final name = result!.calendarName;
          showMessage(
            name == null ? l10n.chatInviteSaved : l10n.chatInviteSavedIn(name),
          );
          if (mounted) setState(() {});
          return;
        case InviteSaveOutcome.noCalendar:
          showMessage(l10n.chatInviteNoCalendar);
          return;
        case InviteSaveOutcome.noAccess || InviteSaveOutcome.notSaved || null:
          // No access, or the calendar did not keep it: the system editor
          // below, where the user sees it saved or not.
          break;
      }
    } on Object catch (error) {
      debugPrint('weft: invitation not saved to the calendar: $error');
    }
    try {
      await addToDeviceCalendar(
        title: invite.title,
        start: invite.start,
        end: invite.end,
        uid: invite.uid,
      );
    } on Object catch (error) {
      debugPrint('weft: add to calendar failed: $error');
      showMessage(l10n.chatCalendarOpenFailed);
    }
  }

  /// Calls off an invitation the user sent: an edit everyone sees, and the
  /// event it became in their own calendar taken out.
  Future<void> _cancelInvite(WeftMessage message) async {
    final invite = message.calendarInvite;
    if (invite == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.chatInviteCancelConfirmTitle),
        content: Text(context.l10n.chatInviteCancelConfirmBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.chatInviteCancelKeep),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.chatInviteCancel),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final text =
        '$kBridgedCancelledMark ${context.l10n.chatInviteCancelled}: '
        '${_bridgedLine(invite)}';
    final sent = await _run(
      () => ref
          .read(chatRepositoryProvider)
          .editCalendarInvite(
            message.roomId,
            message.eventId,
            title: invite.title,
            start: invite.start,
            end: invite.end,
            cancelled: true,
            bridgedText: text,
          ),
    );
    if (!sent) return;
    try {
      await ref
          .read(inviteCalendarProvider)
          ?.follow(
            CalendarInvite(
              uid: invite.uid,
              title: invite.title,
              start: invite.start,
              end: invite.end,
              cancelled: true,
            ),
          );
    } on Object catch (error) {
      debugPrint('weft: cancelled invitation stays in the calendar: $error');
    }
    if (mounted) setState(() {});
  }

  /// Moves a calendar proposal the user already sent. The room sees an edit;
  /// a bridged peer sees their app's own edited-message treatment.
  Future<void> _editInvite(WeftMessage message) async {
    final invite = message.calendarInvite;
    if (invite == null) return;
    final when = await pickInviteTime(context, ref, from: invite.start);
    if (when == null || !mounted) return;
    final end = invite.end;
    await _run(
      () => ref
          .read(chatRepositoryProvider)
          .editCalendarInvite(
            message.roomId,
            message.eventId,
            title: invite.title,
            start: when,
            end: end == null ? null : when.add(end.difference(invite.start)),
          ),
    );
  }

  @override
  Future<void> deleteMessage(WeftMessage message) async {
    if (!await confirmRedaction(context)) return;
    if (!mounted) return;
    await _run(
      () => ref.read(chatRepositoryProvider).redact(_chatId, message.eventId),
    );
  }

  /// The share sheet the rest of the app already uses: forwarding is choosing
  /// a conversation and sending, which is exactly what it does.
  ///
  /// A text message goes with its formatting, mentions and custom emoji, so it
  /// arrives looking like the original; the sheet falls back to the plain words
  /// when they are edited before sending.
  Future<void> _forward(WeftMessage message) async {
    if (!mounted) return;
    await showShareTargetSheet(
      context,
      SharedPayload(
        text: sentDocument(message).plainText,
        formatted: message.kind == MessageKind.text
            ? forwardableText(
                body: message.body,
                formattedBody: message.formattedBody,
              )
            : null,
      ),
    );
  }

  @override
  Future<void> pickReaction(WeftMessage message, {BuildContext? anchor}) async {
    final key = await showEmojiPickerSheet(context, anchorContext: anchor);
    if (key == null || !mounted) return;
    await _react(message, key);
  }

  /// Adds the reader's reaction, or takes it back when it is already there.
  ///
  /// The toggle is decided from the tally rather than from a second server
  /// round trip, and un-reacting redacts [ReactionTally.localEventId] — the
  /// annotation event itself, which aggregation carries precisely because there
  /// is no recovering it from the chip afterwards.
  Future<void> _react(WeftMessage message, String key) async {
    final normalised = normaliseReactionKey(key);
    final existing = message.reactions
        .where((t) => t.key == normalised && t.byLocalUser)
        .firstOrNull;
    if (existing != null) {
      await _toggleReaction(message, existing);
      return;
    }

    ref.read(reactionRecentsProvider.notifier).note(key);
    await _sendReaction(message, key);
  }

  /// Sends [key], and says so plainly when the bridge's network refused it —
  /// a reaction outside the fixed set some networks allow is not a failure the
  /// reader can fix by trying again, and "That did not go through" would
  /// invite exactly that.
  Future<void> _sendReaction(WeftMessage message, String key) async {
    final repository = ref.read(chatRepositoryProvider);
    final l10n = context.l10n;
    await _run(() async {
      try {
        await repository.react(_chatId, message.eventId, key);
      } on ReactionRejectedException catch (rejected) {
        debugPrint('weft: reaction refused: $rejected');
        showMessage(
          l10n.reactionRejectedByNetwork(
            _currentChat()?.entryFor(rejected.network).label ??
                rejected.network.label,
          ),
        );
      }
    });
  }

  Future<void> _toggleReaction(WeftMessage message, ReactionTally tally) async {
    final repository = ref.read(chatRepositoryProvider);
    final localEventId = tally.localEventId;

    if (tally.byLocalUser && localEventId != null) {
      await _run(() => repository.unreact(_chatId, localEventId));
      return;
    }
    ref.read(reactionRecentsProvider.notifier).note(tally.key);
    await _sendReaction(message, tally.key);
  }

  /// Opens the merged contact [userId] belongs to, or null when it belongs to
  /// none.
  VoidCallback? _openerFor(String userId) {
    if (widget.preview) return null;
    final chat = mergedContactChat(
      ref.read(chatRepositoryProvider).identityGraph,
      ref.read(chatsProvider).value,
      userId,
    );
    if (chat == null || chat.id == _chatId) return null;
    return () => unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ContactProfileScreen(chatId: chat.id),
        ),
      ),
    );
  }

  void _openMention(RichMention mention) {
    switch (mention.kind) {
      case MentionKind.roomAlias:
      case MentionKind.roomId:
        final navigator = Navigator.of(context);
        unawaited(
          openRoomLink(
            context,
            repository: ref.read(chatRepositoryProvider),
            link: OpenRoomLink(mention.targetId, eventId: mention.eventId),
            open: (chatId) =>
                _openLinkedChat(navigator, chatId, mention.eventId),
          ),
        );
      case MentionKind.user when _openerFor(mention.targetId) != null:
        _openerFor(mention.targetId)!();
      case MentionKind.user:
      case MentionKind.roomWide:
        // Opening a DM from a mention needs the start-chat flow, which is the
        // same thing `OpenUserLink` is waiting on in the router. Naming the
        // person is the honest interim answer.
        showMessage(mention.targetId);
    }
  }

  /// Opens the conversation a room link resolved to — at the linked message,
  /// when the link was to one.
  ///
  /// A link to a message in this very conversation scrolls to it here rather
  /// than stacking a second copy of the screen: "see above" links usually
  /// point a few screens up the same chat.
  void _openLinkedChat(
    NavigatorState navigator,
    String chatId,
    String? eventId,
  ) {
    if (eventId == null) {
      unawaited(pushChat(navigator, chatId));
    } else if (chatId == _chatId) {
      unawaited(_jumpToLinked(eventId));
    } else {
      unawaited(navigator.push(chatRoute(chatId, eventId: eventId)));
    }
  }

  /// [_jumpTo], saying so when the message is out of reach — a link that is
  /// tapped and then does nothing reads as a broken one.
  Future<void> _jumpToLinked(String eventId) async {
    if (await loadUntil(eventId)) {
      showEvent(eventId);
    } else if (mounted) {
      showMessage(context.l10n.chatSearchNotLoaded);
    }
  }

  /// Asks this chat's bridges, once per open, whether their accounts are
  /// still signed in. Only through their APIs: typing into a bot's chat every
  /// time a conversation opens would fill it with commands.
  void _askConnections(Chat chat) {
    if (_connectionAsked || widget.preview) return;
    _connectionAsked = true;
    final connections = ref.read(signedOutNetworksProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final network in chat.networks) {
        unawaited(connections.check(network));
      }
    });
  }

  /// A bridge refused something sent here. When that is because its account
  /// is signed out, say so, rather than leave a delivered-looking message
  /// that went nowhere.
  Future<void> _onBridgeRefusal(BridgeRefusal refusal) async {
    // Refusals that are about the message, not the account: a reaction the
    // network does not offer, a chat the account may not post in.
    if (refusal.reason case 'm_unsupported' || 'm_no_permission') return;
    final network = _currentChat()?.sources
        .where((source) => source.roomId == refusal.roomId)
        .firstOrNull
        ?.network;
    if (network == null) return;
    final connections = ref.read(signedOutNetworksProvider.notifier);
    if (!ref.read(signedOutNetworksProvider).containsKey(network)) {
      final last = _refusalCheckAt;
      if (last != null &&
          DateTime.now().difference(last) < const Duration(seconds: 30)) {
        return;
      }
      _refusalCheckAt = DateTime.now();
      // A bounce is reason enough to ask through the bot's chat too.
      await connections.check(network, askBot: true, force: true);
    }
    if (!mounted) return;
    if (ref.read(signedOutNetworksProvider).containsKey(network)) {
      _showDisconnectedHint(network);
    }
  }

  /// Says that [network] is signed out, with the way back in.
  void _showDisconnectedHint(ChatNetwork network) {
    final last = _disconnectedHintAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 10)) {
      return;
    }
    _disconnectedHintAt = DateTime.now();
    final l10n = context.l10n;
    showWeftMessage(
      context,
      l10n.chatNetworkDisconnectedSend(network.label),
      action: SnackBarAction(
        label: l10n.bridgesReconnect,
        onPressed: () => unawaited(_reconnect(network)),
      ),
    );
  }

  Future<void> _reconnect(ChatNetwork network) =>
      reconnectNetwork(context, ref, network);

  /// Opens the existing verification flow from the banner.
  ///
  /// No device id: the banner fires when *this* account has an unverified
  /// device, and asking every other device is what lets whichever one the user
  /// can reach answer. The trust is recomputed on return rather than assumed —
  /// the user may well have pressed "Not now".
  Future<void> _verifyOwnDevice() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) =>
            VerificationScreen(onContinue: () => Navigator.of(context).pop()),
      ),
    );
    if (mounted) ref.invalidate(chatTrustProvider(_chatId));
  }

  /// Whether the notice about unverified devices was asked for with its sign,
  /// after it had been put away.
  bool _trustAsked = false;

  /// Whether that notice is up. A device of one's own cannot be put away:
  /// there is something to do about it.
  bool _showsTrust(RoomTrust trust) =>
      trust.hasWarning &&
      (trust.includesOwnDevice ||
          _trustAsked ||
          trust.isNewsTo(ref.watch(unverifiedSeenProvider(_chatId))));

  void _putTrustAway(RoomTrust trust) {
    ref.read(unverifiedSeenProvider(_chatId).notifier).putAway(trust);
    setState(() => _trustAsked = false);
  }

  /// The sign in the bar for as long as a device is unverified. Null where
  /// none is.
  Widget? _trustSign(RoomTrust trust, {required bool open}) => trust.hasWarning
      ? UnverifiedDevicesSign(
          trust: trust,
          open: open,
          onPressed: trust.includesOwnDevice
              ? () => unawaited(_verifyOwnDevice())
              : open
              ? () => _putTrustAway(trust)
              : () => setState(() => _trustAsked = true),
        )
      : null;

  /// The whole page, not single messages: passwords, codes and QR pictures can
  /// be anywhere in what was written with a messenger's sign-in bot.
  @override
  Widget build(BuildContext context) => SecretOnScreen(
    secret: ref.watch(signInBotChatProvider(_chatId)),
    child: _page(context),
  );

  Widget _page(BuildContext context) {
    final unavailable = _unavailable;
    if (unavailable != null) return _unavailableScaffold(context, unavailable);
    if (_awaitsRooms) return _loadingScaffold(context);

    // This conversation, and only when something about it has changed. The
    // inbox re-emits after every sync of every room, and watching it whole
    // rebuilt every bubble on screen each time — the scroll hitch a busy
    // account had for as long as it was syncing. What else a sync can change
    // here (who is typing, who has read what, the messages themselves) comes
    // through [_syncRefresh], which is still on that heartbeat and rebuilds
    // only when one of them did.
    final chatId = _chatId;
    final chat = _alone(
      ref
          .watch(
            chatsProvider.select(
              (chats) => ChatContent.find(chats.value, chatId),
            ),
          )
          ?.chat,
    );
    _peerMarkers = ref.read(chatRepositoryProvider).peerReadUpTo(chatId);
    // Uploads sit *below* the settled messages in a reversed list, which is the
    // bottom of the thread: a photo the user just picked belongs where the next
    // message would go, not above the history they were reading.
    final uploads = widget.only != null
        ? const <UploadTask>[]
        : ref.watch(chatUploadsProvider(_chatId)).value ?? const <UploadTask>[];
    if (chat == null) {
      // Still syncing, or genuinely gone; either way there is nothing to draw
      // yet and the timeline load will settle it.
      //
      // With a bar, because this is where a deep link waits: a conversation
      // that has not arrived holds this screen for as long as
      // [_chatArrivalGrace], and a full-screen spinner with no way off it is
      // not somewhere to leave someone who tapped the wrong notification.
      return _loadingScaffold(context);
    }
    // What the composer sends on: the chat's own leg, or the open reply's.
    final sending = composerChat(chat, _replyNetwork);
    // A status broadcast is read, not answered: the bridge refuses anything
    // sent into it, so there is no composer and no Reply to lead there.
    final answerable = !isStatusBroadcastChat(chat);
    _askConnections(chat);
    final sendNetwork = sending.sendNetwork;
    final signedOut =
        sendNetwork != null &&
        ref.watch(
          signedOutNetworksProvider.select((s) => s.containsKey(sendNetwork)),
        );

    _maybeSuggestReplies(chat);

    // Read once for the whole list rather than per bubble: it is a settings
    // lookup, and the ticks under a hundred messages ask the same question.
    final receiptsEnabled = ref.watch(sendReadReceiptsProvider);
    final blockedSenders = ref.watch(blockedUserIdsProvider);
    final sendFailures =
        ref.watch(sendFailuresProvider).value ?? const <String, SendFailure>{};
    // Watched here and not in the item builder, which runs during layout —
    // after this build has already closed the subscriptions it did not renew.
    // Watched there, the service was dropped and picked up again on every
    // rebuild of the conversation.
    final transcripts = ref.watch(transcriptionServiceProvider);
    // A transcript landed, a job started or failed — on arrival, for an AI
    // feature, or from this view: the bubbles redraw with it.
    ref.watch(transcriptRevisionProvider);
    final grouping = _threadGrouping(chat);
    // What the list actually draws. In the room it is the flat timeline with
    // thread replies folded away behind their roots' indicators; in a thread it
    // is that one thread, newest first — reversed here rather than in
    // `threadMessages`, which returns reading order, because the list widget
    // below is itself reversed.
    final rootId = widget.threadRootId;
    final shown = _shown(
      rootId == null
          ? grouping.messages
          : threadMessages(
              messages: _view.messages,
              rootEventId: rootId,
            ).reversed.toList(growable: false),
      isGroup: chat.isGroup,
    );
    // Not in a thread or a preview: both already are a part of the chat.
    final byTopic =
        context.design.chatByTopic && rootId == null && !widget.preview;
    if (!byTopic) _lens.choose(ChatLens.all, const []);
    final topics = byTopic
        ? ref.watch(chatTopicsProvider(_chatId))
        : const ChatTopics();
    final before = _lens.lens;
    _lens.follow(topics.topics);
    final visible = byTopic ? _lens.through(shown) : shown;
    if (before != _lens.lens) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) jumpToLatest();
      });
    }
    final question = byTopic
        ? ref.watch(nowOpenQuestionProvider(_chatId))
        : null;
    // Photos sent as a batch fold into one album bubble, drawn by the row of
    // the batch's newest photo; the rows of the others draw nothing.
    drawnMessages = visible;
    final galleries = _galleriesFor(visible, grouping);
    // A burst of joins and leaves folds into one line, drawn by its newest.
    final memberships = _membershipsFor(visible);
    // Deleted messages in a row fold into one line the same way, drawn by
    // the run's newest row.
    final deletedRuns = _deletedRunsFor(visible, grouping);
    final rowIndex = _rowIndexFor(visible);
    _unreadLine?.follow(shown, loaded: _view.messages);
    final firstUnread = _unreadLine?.eventId;
    final unreadAt = firstUnread == null ? null : rowIndex.indexOf(firstUnread);
    bool folded(int i) =>
        galleries.hidden.contains(i) ||
        memberships.hidden.contains(i) ||
        deletedRuns.hidden.contains(i);
    // The row that draws message [i]: its own, or the one it is folded into.
    int drawnBy(int i) {
      while (i > 0 && folded(i)) {
        i--;
      }
      return i;
    }

    final unreadRow = unreadAt == null ? null : drawnBy(unreadAt);

    // After the frame rather than during it: an announcement is a platform call
    // and a build is not the place to make one, and the message being announced
    // has to be on screen by the time a reader goes looking for it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      announceIncoming(_view.messages, merged: chat.isMerged, chat: chat);
      countArrivals(visible);
      _placeUnreadLine();
    });

    // Absent while the key store is being read, which is the honest default: a
    // warning that flashes in and out on every open would be trained away
    // within a day. The value, not the provider's state: the trust is re-asked
    // on a timer, and "asking again" is not a reason to rebuild the
    // conversation under the notice.
    final trust = widget.only != null
        ? RoomTrust.none
        : ref.watch(
            chatTrustProvider(
              _chatId,
            ).select((trust) => trust.value ?? RoomTrust.none),
          );
    final showsTrust = _showsTrust(trust);
    final sign = _trustSign(trust, open: showsTrust);

    return Scaffold(
      backgroundColor: context.colors.surfaceContainerLowest,
      // [ChatBody] decides what of it lies under the bar.
      extendBodyBehindAppBar: true,
      // A thread gets a bar of its own rather than the room's. The room's
      // carries a call button, a search and the contact's face, and every one
      // of those is about the conversation rather than about the topic the
      // reader has opened — a call started from inside "Bugs" is a call to the
      // whole group, which is not what the button appears to offer there.
      appBar: rootId != null
          ? _ThreadAppBar(
              chat: chat,
              sign: sign,
              title: switch (_threadTitleFor(rootId, grouping)) {
                final title? => context.l10n.withSpoilerWord(title),
                null => null,
              },
            )
          : searchOpen
          ? searchBar()
          : macSizedToolbar(
              context,
              _LiveChatAppBar(
                presence: _presence,
                mac: context.isMac,
                builder: (presence) => _ChatAppBar(
                  chat: chat,
                  mac: context.isMac,
                  typing: presence.typing,
                  online: presence.online,
                  lastSeen: presence.lastSeen,
                  preview: widget.preview,
                  onSearch: openSearch,
                  onMerge: switch (mergeSideOf(
                    ref.read(chatRepositoryProvider),
                    chat,
                  )) {
                    final side? => () => _mergeWithAnother(side),
                    null => null,
                  },
                  sign: sign,
                ),
              ),
            ),
      body: escapeCancels(
        // Ordered rather than reading order: the timeline comes before the
        // composer whichever way the text runs, and the banner above them both
        // is a warning that has to be met before either.
        child: FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: ChatBody(
            above: [
              if (widget.only case final only?) _SingleChatLine(only),
              if (showsTrust)
                UnverifiedDevicesBanner(
                  trust: trust,
                  onVerify: _verifyOwnDevice,
                  onDismiss: () => _putTrustAway(trust),
                ),
              SmsContactsBanner(
                visible: chat.networks.contains(ChatNetwork.sms),
              ),
              GroupNextEventBar(chat: chat),
              if (byTopic &&
                  (_lens.offersPhotos ||
                      (topics.offered && _lens.count >= kChatTopicsFrom)))
                // In line with the messages and the notice above.
                ChatReadingColumn(
                  enabled: context.isMac,
                  child: ChatLensRow(
                    photos: _lens.offersPhotos,
                    topics: topics,
                    onFind: topics.offered && _lens.count >= kChatTopicsFrom
                        ? () => unawaited(
                            ref
                                .read(chatTopicsProvider(_chatId).notifier)
                                .find(shown),
                          )
                        : null,
                    onStop: ref
                        .read(chatTopicsProvider(_chatId).notifier)
                        .giveUp,
                    lens: _lens.lens,
                    news: _lens.news,
                    onChoose: _look,
                  ),
                ),
            ],
            thread: FocusTraversalOrder(
              order: const NumericFocusOrder(1),
              child: NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  if (_nearsHistory(n)) _loadOlderSoon();
                  return false;
                },
                child: messageList(
                  jumpUp: JumpToNewButton(
                    visible: _unreadLineAbove,
                    onPressed: () => unawaited(_jumpToUnread()),
                  ),
                  indexOfKey: (key) {
                    final i = rowIndex.indexOf(key);
                    return i == null ? null : 1 + uploads.length + i;
                  },
                  itemCount: 1 + uploads.length + visible.length + 1,
                  itemBuilder: (context, index) {
                    // The list is reversed, so index 0 is the bottom of
                    // the screen — which is where someone typing belongs,
                    // under the last thing they said. Always there and
                    // empty while nobody is, so that someone starting
                    // to type redraws this row and not the list.
                    if (index == 0) {
                      return ValueListenableBuilder<_Presence>(
                        valueListenable: _presence,
                        builder: (context, presence, _) =>
                            presence.typing.isEmpty
                            ? const SizedBox.shrink()
                            : _typingBubble(
                                context.l10n,
                                presence.typing,
                                isGroup: chat.isGroup,
                              ),
                      );
                    }
                    index -= 1;
                    if (index < uploads.length) {
                      // Reversed: index 0 is the newest, and the newest upload is
                      // the last one enqueued.
                      return _uploadBubble(
                        chat,
                        uploads[uploads.length - 1 - index],
                      );
                    }
                    final i = index - uploads.length;
                    if (i == visible.length) {
                      return _historyFooter(chat);
                    }
                    if (folded(i)) {
                      // Empty, but keyed: a reply chip that jumps to
                      // one of the album's photos still lands on it.
                      return KeyedSubtree(
                        key: ValueKey(visible[i].eventId),
                        child: SizedBox.shrink(
                          key: messageKeys.putIfAbsent(
                            visible[i].eventId,
                            GlobalKey.new,
                          ),
                        ),
                      );
                    }
                    final gallery = galleries.runs[i];
                    final deletedRun = deletedRuns.runs[i];
                    var message = visible[i];
                    // Transcripts arrive after the event was mapped; overlay the
                    // session cache so a finished transcription shows in place.
                    // Only a clip can have one, and the lookup behind
                    // a cache miss is a database read.
                    final cachedTranscript = message.canTranscribe
                        ? transcripts.cached(
                            message.eventId,
                            roomId: message.roomId,
                          )
                        : null;
                    if (cachedTranscript != null &&
                        message.transcript == null) {
                      message = message.copyWith(
                        transcript: cachedTranscript.text,
                      );
                    }
                    // An album reaches back to its oldest photo, so
                    // the day divider and the sender's name are
                    // decided by what came before the whole batch.
                    final olderIndex =
                        (gallery?.oldestIndex ??
                            memberships.runs[i]?.oldestIndex ??
                            deletedRun?.oldestIndex ??
                            i) +
                        1;
                    final older = olderIndex < visible.length
                        ? visible[olderIndex]
                        : null;
                    Widget row() {
                      final delivery = _effectiveDelivery(
                        message,
                        chat,
                        receiptsEnabled: receiptsEnabled,
                      );
                      // One message, one line in anything copied out of
                      // a drag across several of them — the alternative
                      // is `Hello thereSee you at six`, which is what a
                      // `SelectionArea` does with two children left to
                      // itself.
                      return WeftSelectionLine(
                        key: ValueKey(message.eventId),
                        child: Column(
                          key: messageKeys.putIfAbsent(
                            message.eventId,
                            GlobalKey.new,
                          ),
                          children: [
                            if (needsDayDivider(message, older))
                              DayDivider(
                                date: message.timestamp,
                                onTap: () => jumpToDate(message.timestamp),
                              ),
                            if (i == unreadRow)
                              NewMessagesDivider(key: _unreadLineKey),
                            if (chat.isMerged &&
                                NetworkChangeLine.belongs(
                                  context,
                                  message,
                                  older,
                                ))
                              NetworkChangeLine(
                                network: message.network,
                                bridge: chat
                                    .entryFor(
                                      message.network,
                                      roomId: message.roomId,
                                    )
                                    .bridge,
                                imageHeaders: ref.watch(mediaHeadersProvider),
                              ),
                            for (final hole in HistoryHoleLine.between(
                              _view.holes,
                              message,
                              older,
                            ))
                              _holeLine(hole),
                            // The network narrating the chat, not
                            // anybody in it: a line, not a bubble.
                            if (message.membershipChange case final change?)
                              MembershipLine(
                                changes:
                                    memberships.runs[i]?.changes ?? [change],
                              )
                            else if (message.isNetworkNotice)
                              _NetworkNotice(body: message.body)
                            // Several deleted messages in a row: one
                            // line saying how many, not a row each.
                            else if (deletedRun != null)
                              _DeletedRunLine(count: deletedRun.count)
                            // Someone blocked, in a group the user is
                            // still in: what they said before the
                            // block, folded until asked for.
                            else if (!message.isOwn &&
                                blockedSenders.contains(message.senderId) &&
                                !_revealedBlocked.contains(message.eventId))
                              _BlockedMessage(
                                onShow: () => setState(
                                  () => _revealedBlocked.add(message.eventId),
                                ),
                              )
                            else
                              SwipeToReply(
                                enabled:
                                    !widget.preview &&
                                    answerable &&
                                    !message.redacted,
                                onReply: () => enterComposerContext(
                                  ComposerContext.reply(message),
                                ),
                                child: MessageBubble(
                                  message: message,
                                  bridge: chat
                                      .entryFor(
                                        message.network,
                                        roomId: message.roomId,
                                      )
                                      .bridge,
                                  waiting: message.eventId == question,
                                  conversation: () => _view.messages,
                                  delivery: delivery,
                                  noReceiver: chat.isNoteToSelf,
                                  sendFailure: delivery == DeliveryState.failed
                                      ? sendFailures[message.eventId]
                                      : null,
                                  deliveryIsComplete: deliveryStateIsComplete(
                                    state: delivery,
                                    network: message.network,
                                    receiptsEnabled: receiptsEnabled,
                                  ),
                                  replyPreview: _replyPreviewFor(message),
                                  replyBridge: _quotedBridge(chat, message),
                                  content: gallery == null
                                      ? null
                                      : MediaGallery(
                                          items: gallery.items,
                                          onOpen: widget.preview
                                              ? null
                                              : _openMedia,
                                          onActions: widget.preview
                                              ? null
                                              : (photo) => unawaited(
                                                  _openActions(photo),
                                                ),
                                          onActionsAt: widget.preview
                                              ? null
                                              : (photo, position) => unawaited(
                                                  _openActions(
                                                    photo,
                                                    at: position,
                                                  ),
                                                ),
                                        ),
                                  // Any photo of an album: a jump to one
                                  // lands on the album that draws it.
                                  highlighted:
                                      message.eventId == highlightEventId ||
                                      (gallery?.items.any(
                                            (m) =>
                                                m.eventId == highlightEventId,
                                          ) ??
                                          false),
                                  transcribing:
                                      _transcribing.contains(message.eventId) ||
                                      transcripts.isTranscribing(
                                        message.eventId,
                                      ),
                                  transcriptionError: _transcriptionError(
                                    context,
                                    transcripts.failure(message.eventId),
                                  ),
                                  transcriptionNeedsSetup:
                                      transcripts
                                          .failure(message.eventId)
                                          ?.needsSetup ??
                                      false,
                                  onOpen:
                                      !widget.preview &&
                                          rendersAsAttachment(message)
                                      ? () => _openMedia(message)
                                      : null,
                                  // Not offered at all for a
                                  // network the user keeps away
                                  // from transcription.
                                  onTranscribe:
                                      message.canTranscribe &&
                                          message.transcript == null &&
                                          !transcripts.excludes(message)
                                      ? () => _transcribeOrSetUp(message)
                                      : null,
                                  onRetranscribe:
                                      message.canTranscribe &&
                                          message.transcript != null &&
                                          !transcripts.excludes(message)
                                      ? () => _retranscribe(message)
                                      : null,
                                  onActions: widget.preview
                                      ? null
                                      : () => _openActions(message),
                                  onActionsAt: widget.preview
                                      ? null
                                      : (position) => unawaited(
                                          _openActions(message, at: position),
                                        ),
                                  onCopy: widget.preview
                                      ? null
                                      : () =>
                                            unawaited(copySelectionOr(message)),
                                  onQuickReply: widget.preview
                                      ? null
                                      : () => enterComposerContext(
                                          ComposerContext.reply(message),
                                        ),
                                  onQuickReact: widget.preview
                                      ? null
                                      : (anchor) => unawaited(
                                          pickReaction(message, anchor: anchor),
                                        ),
                                  onEdit: !widget.preview && canEdit(message)
                                      ? () => editMessage(message)
                                      : null,
                                  onDelete:
                                      !widget.preview && canDelete(message)
                                      ? () => unawaited(deleteMessage(message))
                                      : null,
                                  onReact: widget.preview
                                      ? null
                                      : () => unawaited(pickReaction(message)),
                                  onHover: widget.preview
                                      ? null
                                      : (inside) =>
                                            hoverOn(message, inside: inside),
                                  // A story reply quotes an event
                                  // in the broadcast room, which no
                                  // pagination here would reach.
                                  onJumpToReply: _quotesElsewhere(message)
                                      ? null
                                      : (eventId) => _jumpTo(eventId),
                                  onToggleReaction: widget.preview
                                      ? null
                                      : (tally) =>
                                            _toggleReaction(message, tally),
                                  onAddReaction: widget.preview
                                      ? null
                                      : (anchor) => pickReaction(
                                          message,
                                          anchor: anchor,
                                        ),
                                  onShowReactionSenders: (tally) =>
                                      showReactionSendersSheet(
                                        context,
                                        tally: tally,
                                        nameFor: _nameFor,
                                        avatarFor: (senderId) => ref
                                            .read(chatRepositoryProvider)
                                            .avatarUrlFor(
                                              senderId,
                                              roomId: message.roomId,
                                            ),
                                        onOpen: _openerFor,
                                      ),
                                  onOpenSender: chat.isGroup && !message.isOwn
                                      ? _openerFor(message.senderId)
                                      : null,
                                  onTapLink: openLink,
                                  onTapMention: _openMention,
                                  // Null inside a thread: the root is the
                                  // thing being read, and an indicator on it
                                  // would be a way back to where the reader
                                  // already is.
                                  thread: rootId == null
                                      ? grouping.threadFor(message)
                                      : null,
                                  onOpenThread: widget.preview
                                      ? null
                                      : () => _openThread(message.eventId),
                                  onRespondInvite:
                                      message.calendarInvite == null
                                      ? null
                                      : (reply, proposedStart) =>
                                            _respondInvite(
                                              message,
                                              reply,
                                              proposedStart,
                                            ),
                                  onAddInviteToCalendar:
                                      message.calendarInvite == null
                                      ? null
                                      : () => _addInviteToCalendar(message),
                                  onOpenInviteInApp:
                                      message.calendarInvite == null ||
                                          !canOpenInCalendarApp
                                      ? null
                                      : (origin) =>
                                            _openInviteInApp(message, origin),
                                  onEditInvite: message.calendarInvite == null
                                      ? null
                                      : () => _editInvite(message),
                                  onCancelInvite: message.calendarInvite == null
                                      ? null
                                      : () => _cancelInvite(message),
                                  inviteSaved: _inviteSaved(
                                    message.calendarInvite,
                                  ),
                                  onVote: message.kind == MessageKind.poll
                                      ? (answers) => _run(
                                          () => ref
                                              .read(chatRepositoryProvider)
                                              .votePoll(
                                                message.roomId,
                                                message.eventId,
                                                answers,
                                              ),
                                        )
                                      : null,
                                  onEndPoll:
                                      message.isOwn &&
                                          message.poll?.ended == false &&
                                          (ref
                                                  .watch(
                                                    pollSupportProvider(
                                                      message.roomId,
                                                    ),
                                                  )
                                                  .value
                                                  ?.canEnd ??
                                              false)
                                      ? () => _endPoll(message)
                                      : null,
                                  showNetwork: chat.isMerged,
                                  showSender: chat.isGroup,
                                  previousAt: older?.timestamp,
                                  // Not after a folded line either:
                                  // the bubble below it starts afresh.
                                  groupedWithPrevious:
                                      i != unreadRow &&
                                      !deletedRuns.runs.containsKey(
                                        olderIndex,
                                      ) &&
                                      groupsWith(message, older),
                                  groupedWithNext:
                                      i > 0 &&
                                      drawnBy(i - 1) != unreadRow &&
                                      !deletedRuns.runs.containsKey(i - 1) &&
                                      !needsDayDivider(
                                        visible[i - 1],
                                        message,
                                      ) &&
                                      groupsWith(visible[i - 1], message),
                                ),
                              ),
                            if (_seenAt(message) case final DateTime seen)
                              Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  top: 2,
                                  end: WeftSpace.xs,
                                ),
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: Text(
                                    _seenLabel(context.l10n, seen),
                                    style: context.text.labelSmall?.copyWith(
                                      color: context.colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            if (i == 0)
                              for (final hole in HistoryHoleLine.below(
                                _view.holes,
                                message,
                              ))
                                _holeLine(hole),
                          ],
                        ),
                      );
                    }

                    // The ticks and the "Seen" line under the user's
                    // own messages follow the other side's receipts,
                    // and nothing else on the row does.
                    if (!message.isOwn) return row();
                    return ValueListenableBuilder<int>(
                      key: ValueKey(message.eventId),
                      valueListenable: _peerReceipts,
                      builder: (context, _, _) => row(),
                    );
                  },
                ),
              ),
            ),
            below: [
              // A preview is a look, not a place to answer from: no composer,
              // and none of the state that hangs off one.
              if (!widget.preview) _ScheduledSendsBar(chatId: _chatId),
              if (!widget.preview && _quick != null)
                _QuickMessageBar(
                  draft: _quick!,
                  onRegenerate: () =>
                      unawaited(_writeQuickMessage(chat, _quick!.message)),
                  onDismiss: _dismissQuickMessage,
                ),
              if (!widget.preview && _aiDraft != null)
                AiDraftBar(
                  busy: _aiDraft!.busy,
                  onCancel: _dismissAiDraft,
                  onRegenerate: () => unawaited(
                    _writeReply(chat, _aiDraft!.mode, regenerate: true),
                  ),
                  onUndo: _aiDraft!.busy ? null : _undoAiDraft,
                ),
              if (!widget.preview &&
                  !_recording &&
                  _aiDraft == null &&
                  _aiChips.isNotEmpty)
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: composer,
                  builder: (context, value, _) => value.text.trim().isNotEmpty
                      ? const SizedBox.shrink()
                      : AiReplyChips(
                          suggestions: _aiChips,
                          onDraft:
                              ref.watch(aiComposerStateProvider) ==
                                  AiComposerState.ready
                              ? () => unawaited(
                                  _writeReply(chat, ReplyDraftMode.reply),
                                )
                              : null,
                          onPick: _pickAiChip,
                          onDismiss: () => setState(() => _aiChips = const []),
                        ),
                ),
              if (!widget.preview)
                NetworkDisconnectedBanner(
                  network: signedOut ? sendNetwork.label : null,
                  onReconnect: () => unawaited(_reconnect(sendNetwork!)),
                ),
              if (!widget.preview && !answerable) const _StatusReadOnlyBar(),
              if (!widget.preview && answerable && !_recording)
                ComposerLinkPreviewBar(
                  controller: _linkPreview,
                  network:
                      composerContext?.message.network ??
                      sending.sendNetwork ??
                      ChatNetwork.unknown,
                ),
              if (!widget.preview && answerable)
                FocusTraversalOrder(
                  order: const NumericFocusOrder(2),
                  child: _recording
                      ? VoiceRecordingBar(
                          onCancel: () => setState(() => _recording = false),
                          onSend: (recording) =>
                              _sendVoiceNote(sending, recording),
                        )
                      : ChatComposer(
                          chat: sending,
                          controller: composer,
                          focusNode: composerFocus,
                          composing: composerContext,
                          onCancelContext: cancelComposerContext,
                          onSend: _send,
                          onAttach: (anchor, emojiAndStickers) => _attach(
                            sending,
                            anchor: anchor,
                            emojiAndStickers: emojiAndStickers,
                          ),
                          onOpenPicker: (anchor) =>
                              _openComposerPicker(sending, anchor),
                          onPaste: () => unawaited(_paste(sending)),
                          sendOnEnter: ref.watch(sendOnEnterProvider),
                          sendWithReturn: ref.watch(sendWithReturnProvider),
                          onPickNetwork: _pickNetwork,
                          onRecordVoice: () => setState(() {
                            _recordingFor = sending;
                            _recording = true;
                          }),
                          inThread: rootId != null,
                          aiButton: _aiButton(chat),
                          onEditLast: switch (_lastEditable()) {
                            final message? => () => editMessage(message),
                            null => null,
                          },
                        ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// One in-flight upload, wearing the same bubble chrome a sent message wears.
  ///
  /// Built from [uploadEchoMessage] rather than from a hand-made widget so the
  /// thread does not visibly change shape at the moment the event lands: the
  /// network hairline, the grouping padding and the timestamp row are literally
  /// the ones the settled bubble will use.
  Widget _uploadBubble(Chat chat, UploadTask task) {
    final network =
        chat.sources
            .where((s) => s.roomId == task.roomId)
            .firstOrNull
            ?.network ??
        chat.networks.firstOrNull ??
        ChatNetwork.matrix;
    final repository = ref.read(chatRepositoryProvider);

    final message = uploadEchoMessage(
      task,
      network: network,
      senderId: _localSenderId,
    );
    return MessageBubble(
      message: message,
      delivery: message.deliveryState,
      content: UploadProgressBubble(
        task: task,
        own: true,
        onCancel: () => repository.cancelUpload(task.id),
        onRetry: () => repository.retryUpload(task.id),
        onResend: switch (repository) {
          final MediaSender sender => ({required bool smaller}) => unawaited(
            sender.resendUpload(task.id, smaller: smaller),
          ),
          _ => null,
        },
      ),
      showNetwork: chat.isMerged,
      groupedWithPrevious: false,
    );
  }

  Widget _holeLine(TimelineHole hole) => HistoryHoleLine(
    network: hole.network,
    loading: _loading && _askedFor,
    onLoad: () => unawaited(loadOlder(asked: true)),
  );

  /// What stands above the oldest message.
  Widget _historyFooter(Chat chat) {
    if (_threadBegun) return const SizedBox.shrink();
    return ValueListenableBuilder(
      valueListenable: _toppingUp,
      builder: (context, toppingUp, _) => HistoryFooter(
        retrying: _askedFor && (_retrying || _view.incomplete),
        state: _loading || toppingUp || _timeline == null
            ? HistoryState.loading
            : _historyFailed || _view.incomplete
            ? HistoryState.failed
            : _view.hasMoreHistory
            ? HistoryState.more
            : chat.networks.any(
                (n) => n != ChatNetwork.matrix && n != ChatNetwork.sms,
              )
            ? HistoryState.bridgedBeginning
            : HistoryState.beginning,
        onLoad: () => unawaited(loadOlder(asked: true)),
      ),
    );
  }

  Widget _loadingScaffold(BuildContext context) => Scaffold(
    appBar: const WeftAppBar(),
    body: Center(
      child: Semantics(
        liveRegion: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: WeftSpace.lg),
            Text(
              context.l10n.chatOpening,
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _unavailableScaffold(BuildContext context, String message) {
    // It came apart, and nobody has said yet who of them it goes on as.
    final waiting = ref
        .watch(waitingSeparationsProvider)
        .where((w) => w.id == widget.chatId)
        .firstOrNull;
    return Scaffold(
      appBar: const WeftAppBar(),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(WeftSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.chat_bubble_outline_rounded,
                size: 40,
                color: context.colors.onSurfaceVariant,
              ),
              const SizedBox(height: WeftSpace.lg),
              Text(
                waiting == null ? message : context.l10n.separatedAskBody,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: WeftSpace.sm),
              Text(
                waiting != null
                    ? waiting.text == null
                          ? context.l10n.separatedAskRest
                          : context.l10n.separatedAskText
                    : _unavailableHint ?? context.l10n.chatUnavailableHint,
                textAlign: TextAlign.center,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
              if (waiting != null)
                TextButton(
                  onPressed: () =>
                      unawaited(askWhoStays(context, ref, waiting)),
                  child: Text(context.l10n.separatedAskChoose),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Auto-detection sometimes picks wrong on short clips; the fix is one
  /// long-press away, not a settings hunt.
  Future<void> _retranscribe(WeftMessage message) async {
    const languages = {
      'en': 'English',
      'de': 'Deutsch',
      'es': 'Español',
      'fr': 'Français',
      'it': 'Italiano',
      'pt': 'Português',
      'pl': 'Polski',
      'ru': 'Русский',
      'tr': 'Türkçe',
      'ar': 'العربية',
      'zh': '中文',
      'ja': '日本語',
      'hi': 'हिन्दी',
    };
    final language = await showWeftPanel<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.xl),
            child: Text(context.l10n.messageActionRetranscribe),
          ),
          for (final entry in languages.entries)
            ListTile(
              title: Text(entry.value),
              onTap: () => Navigator.of(context).pop(entry.key),
            ),
        ],
      ),
    );
    if (language != null) await _transcribe(message, language: language);
  }

  /// Why [failure] happened, for the bubble: the language Cohere Nano does
  /// not know named in the reader's language, anything else as reported.
  String? _transcriptionError(
    BuildContext context,
    TranscriptionFailure? failure,
  ) {
    if (failure == null) return null;
    final language = failure.unsupportedLanguage;
    if (language == null) return failure.message;
    return context.l10n.chatTranscriptionLanguageUnsupported(
      kTranscriptionLanguages[language] ?? language,
    );
  }

  /// The bubble's Transcribe button: a retry, or the way to set
  /// transcription up when that is why the last try failed.
  Future<void> _transcribeOrSetUp(WeftMessage message) {
    final failure = ref
        .read(transcriptionServiceProvider)
        .failure(message.eventId);
    return failure?.needsSetup ?? false
        ? _setUpTranscription(message)
        : _transcribe(message);
  }

  /// Goes where transcription is set up, after a voice message failed for
  /// want of a model or an endpoint: the Pro screen in a build where
  /// transcription is locked, the local models otherwise. Back from there
  /// with something usable, the bubble offers Transcribe again — it does not
  /// start by itself, so nothing is sent anywhere the user did not tap for.
  Future<void> _setUpTranscription(WeftMessage message) async {
    if (!ref.read(proControllerProvider).unlocks(ProFeature.transcription)) {
      pushProScreen(context);
      return;
    }
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const ModelsScreen()));
    if (!mounted) return;
    final service = ref.read(transcriptionServiceProvider);
    if (await service.isConfigured) service.forgetFailure(message.eventId);
  }

  Future<void> _transcribe(WeftMessage message, {String? language}) async {
    if (_transcribing.contains(message.eventId)) return;
    setState(() => _transcribing.add(message.eventId));
    // On-device whisper takes seconds, and the only sign it started is a
    // spinner replacing a button inside a bubble the reader may not be on.
    // Both ends are announced for the same reason the button exists at all.
    announce(context, context.l10n.attachmentTranscribing);

    final service = ref.read(transcriptionServiceProvider);
    ref.read(usageStatsProvider).aiUsed(AiUsage.transcribe);
    try {
      final transcript = await service.transcribe(
        message,
        languageOverride: language,
      );
      if (!mounted) return;
      setState(() {});
      announce(
        context,
        context.l10n.attachmentTranscriptLabel(transcript.text),
      );
    } on TranscriptionNotSetUp {
      // The model's English instructions are no use in a snackbar: say it in
      // the reader's language, with the way to fix it one tap away.
      if (!mounted) return;
      final l10n = context.l10n;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(l10n.chatTranscriptionNotSetUp),
            action: SnackBarAction(
              label: l10n.attachmentTranscriptionSetUp,
              onPressed: () => unawaited(_setUpTranscription(message)),
            ),
          ),
        );
    } on UnsupportedTranscriptionLanguage catch (e) {
      if (!mounted) return;
      showMessage(
        context.l10n.chatTranscriptionLanguageUnsupported(
          kTranscriptionLanguages[e.language] ?? e.language,
        ),
      );
    } on Object catch (e) {
      // Deliberately Object, not Exception: a native transcription backend can
      // fail with an Error, and swallowing that made the button look inert.
      debugPrint('weft: transcription failed for ${message.eventId}: $e');
      if (!mounted) return;
      showMessage(context.l10n.chatTranscriptionFailed('$e'));
    } finally {
      if (mounted) setState(() => _transcribing.remove(message.eventId));
    }
  }

  /// Sends, replies or saves an edit, depending on what the composer is in.
  ///
  /// The context is cleared *before* the round trip, not after: the composer
  /// has already been emptied, and a bar still saying "Replying to Anna" over
  /// an empty field is a state the user cannot get out of by typing.
  /// Whether the composer row is currently the voice recorder.
  bool _recording = false;

  /// The chat that was on screen when the recording began.
  Chat? _recordingFor;

  Future<void> _sendVoiceNote(Chat chat, VoiceRecording recording) async {
    // For the chat it was begun in, which may have come apart while the user
    // was speaking.
    final wanted = await _staysFor(_recordingFor ?? chat);
    if (!mounted) return;
    setState(() => _recording = false);
    if (!wanted) return;
    final problems = await sendAttachments(
      context.l10n,
      ref.read(chatRepositoryProvider),
      _chatId,
      [recording.source],
      via: chat.sendNetwork,
      isVoiceNote: true,
      durationMs: recording.durationMs,
    );
    if (problems.isNotEmpty && mounted) showMessage(problems.first);
  }

  /// Long-press on Send: pick a moment, park the text in the outbox.
  Future<void> _sendLater(Chat chat) async {
    final text = composer.text.trim();
    if (text.isEmpty) {
      showMessage(context.l10n.chatWriteBeforeSchedule);
      return;
    }
    final when = await pickFutureDateTime(context, from: DateTime.now());
    if (when == null || !mounted) return;
    if (!when.isAfter(DateTime.now())) {
      showMessage(context.l10n.chatTimeAlreadyPast);
      return;
    }
    // The composer holds another chat's text by now.
    if (_stillFor(chat) == null) {
      showMessage(context.l10n.chatChangedNotSent);
      return;
    }

    ref
        .read(messageSchedulerProvider.notifier)
        .schedule(
          ScheduledMessage(
            id: 'send-${DateTime.now().microsecondsSinceEpoch}',
            chatId: _chatId,
            chatTitle: chat.title,
            body: text,
            dueAtMs: when.millisecondsSinceEpoch,
            networkId: chat.sendNetwork?.id,
            roomId: switch (chat.sendNetwork) {
              final network? => chat.sourceFor(network)?.roomId,
              null => null,
            },
          ),
        );
    composer.clear();
    showMessage(
      context.l10n.chatScheduledFor(DateFormat.MMMEd().addClock().format(when)),
    );
  }

  /// The room of the open thread, once its first message was seen.
  String? _threadRoom;

  /// Whether the rooms of [chat] are not those [composing] or the open thread
  /// is about, or the chat is none at the moment.
  bool _cameApart(Chat? chat, ComposerContext? composing) {
    if (chat == null) {
      return _timelineChatId == null || !_isListed(_chatId);
    }
    final rootId = widget.threadRootId;
    if (rootId != null) {
      _threadRoom ??= _view.messages
          .where((m) => m.eventId == rootId)
          .firstOrNull
          ?.roomId;
    }
    return [
      _threadRoom,
      composing?.message.roomId,
    ].nonNulls.any((room) => !chat.roomIds.contains(room));
  }

  Future<void> _send() async {
    final text = composer.text.trim();
    if (text.isEmpty) return;
    final composing = composerContext;
    final chat = _currentChat();
    final target = _chatId;
    // Who would get it is not clear, or not who it was written to.
    if (_cameApart(chat, composing)) {
      showMessage(context.l10n.chatChangedNotSent);
      return;
    }
    final via = chat == null
        ? null
        : composerChat(chat, _replyNetwork).sendNetwork;
    // Sent all the same — the bridge may know better than the last answer —
    // but not without saying where it is likely to end.
    if (via != null && ref.read(signedOutNetworksProvider).containsKey(via)) {
      _showDisconnectedHint(via);
    }
    // Read before the field is emptied, which forgets the card: what was
    // shown, dismissed or still being looked up is decided here.
    final deciding = _linkPreview.decisionFor(text);
    composer.clear();
    _linkPreview.reset();
    setState(() {
      composerContext = null;
      _replyNetwork = null;
    });

    final repository = ref.read(chatRepositoryProvider);
    // At most the controller's grace period: a lookup slower than that is
    // left behind and the message goes out without a card.
    final linkPreview = await deciding;
    final previews = linkPreview == null || repository is! LinkPreviewSender
        ? null
        : repository as LinkPreviewSender;
    // Merged or taken apart in that moment.
    final now = chat == null || !mounted ? chat : _stillFor(chat);
    if (chat != null && now == null && mounted) {
      final keeper = repository.chatForRoom(target)?.id ?? target;
      _drafts.keep(keeper, _joinTexts(_drafts.draftFor({keeper}), text));
      _onStateRestored();
      showMessage(context.l10n.chatChangedNotSent);
      return;
    }
    final chatId = now?.id ?? target;
    final rootId = widget.threadRootId;
    final bool sent;
    switch (composing?.mode) {
      case ComposerMode.edit:
        await _run(
          () => previews != null
              ? previews.editMessage(
                  chatId,
                  composing!.message.eventId,
                  text,
                  linkPreview: linkPreview,
                )
              : repository.editMessage(
                  chatId,
                  composing!.message.eventId,
                  text,
                ),
        );
        // Deliberately no `_noteSend`: an edit is not a message sent to this
        // conversation, and counting it would push a chat up the share ranker
        // for a typo the user fixed.
        return;
      // A thread is a *place*, so it wins over the reply. A reply typed inside
      // a thread is still a message in that thread — sent as a plain reply it
      // lands in the room instead, visible to everyone and out of the thread
      // the user was looking at, which is not recoverable except by deleting
      // it. The reply target rides along as the quote it was.
      case ComposerMode.reply when rootId != null:
        sent = await _run(
          () => previews != null
              ? previews.sendThreadReply(
                  chatId,
                  text,
                  threadRootId: rootId,
                  replyToEventId: composing!.message.eventId,
                  threadLatestEventId: _newestInThread(rootId),
                  linkPreview: linkPreview,
                )
              : repository.sendThreadReply(
                  chatId,
                  text,
                  threadRootId: rootId,
                  replyToEventId: composing!.message.eventId,
                  threadLatestEventId: _newestInThread(rootId),
                ),
        );
      // On the leg the chip showed. When that is not the quoted message's own
      // (the user picked another while replying), the repository sends it
      // there without the quote: see `replyQuotesOn`.
      case ComposerMode.reply:
        sent = await _run(
          () => previews != null
              ? previews.sendReply(
                  chatId,
                  text,
                  replyToEventId: composing!.message.eventId,
                  via: via,
                  linkPreview: linkPreview,
                )
              : repository.sendReply(
                  chatId,
                  text,
                  replyToEventId: composing!.message.eventId,
                  via: via,
                ),
        );
      case null when rootId != null:
        sent = await _run(
          () => previews != null
              ? previews.sendThreadReply(
                  chatId,
                  text,
                  threadRootId: rootId,
                  threadLatestEventId: _newestInThread(rootId),
                  linkPreview: linkPreview,
                )
              : repository.sendThreadReply(
                  chatId,
                  text,
                  threadRootId: rootId,
                  threadLatestEventId: _newestInThread(rootId),
                ),
        );
      case null:
        sent = await _run(
          () => previews != null
              ? previews.send(
                  chatId,
                  text,
                  via: chatId == target ? null : via,
                  linkPreview: linkPreview,
                )
              : repository.send(
                  chatId,
                  text,
                  via: chatId == target ? null : via,
                ),
        );
    }
    // A text that did not go out is nowhere in the chat, unlike a message with
    // "Not sent" under it. So its words go back to where they were written.
    if (!sent && mounted && via == ChatNetwork.sms && composer.text.isEmpty) {
      composer.text = text;
    }
    // The message is the retraction: nothing is being typed any more.
    _typingSent = false;
    unawaited(
      repository.setTyping(chatId, typing: false).catchError((Object e) {}),
    );
    _noteSend();
    if (sent) ref.read(reviewPrompterProvider)?.noteMessageSent();
  }

  /// What to call the open thread in the bar.
  ///
  /// The grouping's answer when it has one — which it does not, inside the
  /// thread view: the replies have been *taken out* of the flat list to build
  /// it, so the root has no thread hanging off it here. So this asks the
  /// messages directly, the same way `groupThreads` would, and falls back to
  /// the generic word when the root has not been paginated in yet.
  String? _threadTitleFor(String rootEventId, ThreadGrouping grouping) {
    final known = grouping.threads[rootEventId]?.title;
    if (known != null) return known;

    final belonging = threadMessages(
      messages: _view.messages,
      rootEventId: rootEventId,
    );
    final root = belonging.where((m) => m.eventId == rootEventId).firstOrNull;
    if (root == null) return null;
    return threadTitle(
      root,
      belonging.where((m) => m.eventId != rootEventId).toList(growable: false),
    );
  }

  /// The newest loaded event in [rootEventId]'s thread, for the spec's reply
  /// fallback.
  ///
  /// The root itself when nothing has been said yet, which is the honest answer
  /// for an empty thread and what the first reply into one has to point at.
  String _newestInThread(String rootEventId) {
    final belonging = threadMessages(
      messages: _view.messages,
      rootEventId: rootEventId,
    );
    return belonging.isEmpty ? rootEventId : belonging.last.eventId;
  }

  /// Opens the thread hanging off [rootEventId] as a screen of its own.
  ///
  /// A push rather than a pane, on every surface. A thread is a place the reader
  /// goes *into* and comes back out of, and the back gesture is the whole of
  /// what makes that reversible — a thread swapped into the same pane leaves
  /// them in a conversation that looks like the one they were in and is not.
  ///
  /// The same widget with a root set: see [ChatView.threadRootId].
  Future<void> _openThread(String rootEventId) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ChatView(chatId: widget.chatId, threadRootId: rootEventId),
      ),
    );
    // The thread was almost certainly read while it was open, and the room's
    // own receipt may well have moved with it. Rebuilding is what takes the
    // unread badge off the indicator the reader is about to be looking at
    // again.
    if (mounted) _refresh();
  }

  @override
  void cancelComposerContext() {
    // Cancelling an edit empties the field, because what is in it is the
    // *message's* words — put there by [_startEdit], not typed. Leaving them
    // behind would arm the composer with a duplicate of a message that is
    // already in the thread. Cancelling a reply keeps the text, which the user
    // did type and may still want to send.
    if (composerContext?.mode == ComposerMode.edit) {
      composer.clear();
      _linkPreview.reset();
    }
    setState(() {
      composerContext = null;
      _replyNetwork = null;
    });
  }

  /// Tells the share-target ranker this conversation was written to.
  ///
  /// The echo moves the chat up on recency by itself; what only this call site
  /// knows is that the *user* sent it, which is the frequency term — the
  /// difference between the conversations that made a noise and the ones they
  /// talk in. Not awaited: nothing on screen waits for a launcher.
  void _noteSend() =>
      unawaited(ref.read(shareShortcutServiceProvider).noteSend(_chatId));

  /// Opens [message] full screen, in the company of the rest of the
  /// conversation's media.
  ///
  /// The gallery is built from the *loaded* timeline rather than fetched: it is
  /// the pictures the user has already scrolled past, which is what "swipe to
  /// the previous photo" means to them. Anything the viewer can only show on its
  /// own — a PDF, a song — opens as a gallery of one rather than being dropped
  /// between two photographs.
  void _openMedia(WeftMessage message) {
    final gallery = viewableMedia(_view.messages);
    final index = gallery.indexWhere(
      (m) => m.eventId == message.eventId && m.roomId == message.roomId,
    );
    unawaited(
      openMediaViewer(
        context,
        items: index < 0 ? [message] : gallery,
        initialIndex: index < 0 ? 0 : index,
        windowOwner: this,
        actions: MediaViewerActions(
          onReply: switch (_currentChat()) {
            final chat? when isStatusBroadcastChat(chat) => null,
            _ => (item) => enterComposerContext(ComposerContext.reply(item)),
          },
          onForward: (item) => unawaited(_forward(item)),
          onReact: (item) => unawaited(pickReaction(item)),
        ),
      ),
    );
  }

  /// A pick on the chip is the user's, and wins. While a reply is open it
  /// also replaces the reply's hold, so the chip shows it at once and the
  /// reply goes out there; it is persisted as always, so it is still the
  /// choice after the reply is sent or cancelled.
  void _pickNetwork(ChatNetwork network) {
    if (composerContext?.mode == ComposerMode.reply) {
      setState(() => _replyNetwork = network);
    }
    unawaited(
      ref.read(chatRepositoryProvider).setSendNetwork(_chatId, network),
    );
  }

  /// Pick → confirm → send, in that order.
  ///
  /// Three separate steps because each can be abandoned and none of them should
  /// leave anything behind: dismissing the source sheet picks nothing, cancelling
  /// the preview sends nothing, and removing every file from the preview is the
  /// same as cancelling it.
  /// ⌘V, which on a desktop is as often a screenshot as a sentence.
  ///
  /// Images win when there are any: someone who has just copied a picture and
  /// pressed paste in a chat wants the picture. Anything else falls straight
  /// through to the framework's own paste — the key was intercepted to ask the
  /// question, and text has to end up in the field exactly as it did before.
  Future<void> _paste(Chat chat) async {
    final images = await const ClipboardImages().read();
    if (!mounted) return;

    if (images.isEmpty) {
      await pasteText();
      return;
    }

    final confirmed = await _confirmAttachments(chat, images);
    if (confirmed == null || confirmed.sources.isEmpty || !mounted) return;
    await _sendAttachments(chat, confirmed);
  }

  Future<void> _attach(
    Chat chat, {
    BuildContext? anchor,
    bool emojiAndStickers = false,
  }) async {
    final picker = ref.read(attachmentPickerProvider);
    final network = chat.sendNetwork;
    final roomId = network == null ? null : chat.sourceFor(network)?.roomId;
    final pollSupport = roomId == null
        ? const PollSupport.unavailable()
        : await ref.read(chatRepositoryProvider).pollSupport(roomId);
    if (!mounted) return;
    final source = await showAttachmentSourceSheet(
      context,
      picker,
      pollUnavailableReason: pollSupport.available
          ? null
          : context.l10n.attachSourcePollUnavailable(
              network == null
                  ? ChatNetwork.unknown.label
                  : chat.entryFor(network).label,
            ),
      paperless: ref.read(paperlessProvider) != null,
      emojiAndStickers: emojiAndStickers,
      quickMessage:
          !chat.isNoteToSelf &&
          !ref.read(
            aiFeatureSwitchedOffProvider(AiFeatureSwitch.quickMessages),
          ),
      quickMessageLocked: !ref
          .read(proControllerProvider)
          .unlocks(ProFeature.aiReplies),
      // The button may have gone while the room was asked about polls.
      anchorContext: anchor != null && anchor.mounted ? anchor : null,
    );
    if (source == null || !mounted) return;

    if (source == AttachmentPickSource.emojiAndStickers) {
      await _openComposerPicker(
        chat,
        anchor != null && anchor.mounted ? anchor : context,
      );
      return;
    }
    if (source == AttachmentPickSource.quickMessage) {
      // Not anchored to the button: the attach menu it pointed from has
      // closed, as it has before the paperless picker opens.
      await _pickQuickMessage(chat);
      return;
    }

    if (source == AttachmentPickSource.location) {
      await _shareLocation(chat);
      return;
    }
    if (source == AttachmentPickSource.poll) {
      await _createPoll(chat, pollSupport);
      return;
    }
    if (source == AttachmentPickSource.calendar) {
      await _createCalendarInvite(chat);
      return;
    }
    if (source == AttachmentPickSource.sendLater) {
      await _sendLater(chat);
      return;
    }
    if (source == AttachmentPickSource.paperless) {
      final staged = await showPaperlessPickerSheet(context, ref);
      if (staged == null || !mounted) return;
      final confirmed = await _confirmAttachments(chat, [staged]);
      if (confirmed == null || confirmed.sources.isEmpty || !mounted) return;
      await _sendAttachments(chat, confirmed);
      return;
    }

    final pickerFailed = context.l10n.chatPickerFailed;
    final keeper = ref.read(cameraPhotoKeeperProvider);
    final List<AttachmentSource> picked;
    try {
      picked = await picker.pick(source);
    } on Object catch (error) {
      // Deliberately Object: a picker is a method channel, and a platform that
      // denies the photo permission throws rather than returning nothing.
      debugPrint('weft: attachment picker failed: $error');
      showMessage(pickerFailed);
      return;
    }
    keeper.onPicked(source, picked);
    if (picked.isEmpty || !mounted) return;

    final confirmed = await _confirmAttachments(chat, picked);
    if (mounted) unawaited(tellIfPhotoNotKept(context));
    if (confirmed == null || confirmed.sources.isEmpty || !mounted) return;

    await _sendAttachments(chat, confirmed);
  }

  /// The composer's emoji and stickers panel. An emoji goes in at the caret;
  /// a sticker is sent at once, into the room the next message would go to,
  /// or the open thread's.
  Future<void> _openComposerPicker(Chat chat, BuildContext anchor) async {
    final target = _stickerTarget(chat);
    final pick = await showComposerPicker(
      context,
      anchorContext: anchor,
      roomId: target?.roomId,
      stickers: target != null && ref.read(stickerPacksProvider) != null,
    );
    if (pick == null || !mounted) return;
    switch (pick) {
      case EmojiPick(:final emoji):
        insertIntoComposer(emoji);
      case StickerPick(:final sticker):
        if (!await _staysFor(chat) || !mounted) return;
        await _sendSticker(
          _stillFor(chat) == null
              ? _stickerTarget(_currentChat()!) ?? target!
              : target!,
          sticker,
        );
    }
  }

  /// Where a sticker sent now lands: the thread's room and root when a thread
  /// is open, else the chat's send leg. Null while editing — a message is not
  /// edited into a sticker — and on SMS, which cannot carry one.
  ({String roomId, String? threadRootId})? _stickerTarget(Chat chat) {
    if (composerContext?.mode == ComposerMode.edit) return null;
    final rootId = widget.threadRootId;
    if (rootId != null) {
      final root = _view.messages.where((m) => m.eventId == rootId).firstOrNull;
      return root == null ? null : (roomId: root.roomId, threadRootId: rootId);
    }
    if (chat.sources.isEmpty) return null;
    final source = sendSourceFor(chat);
    if (source.network == ChatNetwork.sms) return null;
    return (roomId: source.roomId, threadRootId: null);
  }

  Future<void> _sendSticker(
    ({String roomId, String? threadRootId}) target,
    Sticker sticker,
  ) async {
    final failed = context.l10n.stickerSendFailed;
    try {
      await ref
          .read(stickerPacksProvider)
          ?.send(target.roomId, sticker, threadRootId: target.threadRootId);
    } on Object catch (error) {
      debugPrint('weft: sending a sticker failed: $error');
      showMessage(failed);
    }
  }

  Future<void> _saveSticker(WeftMessage message) async {
    final l10n = context.l10n;
    final packs = ref.read(stickerPacksProvider);
    if (packs == null) return;
    try {
      final saved = await packs.saveSticker(
        message.roomId,
        message.eventId,
        packName: l10n.stickersPersonalPack,
      );
      showMessage(saved ? l10n.stickerSaved : l10n.stickerAlreadySaved);
    } on Object catch (error) {
      debugPrint('weft: saving a sticker failed: $error');
      showMessage(l10n.stickerSaveFailed);
    }
  }

  /// Sends each confirmed file, reporting the ones that will never be sent.
  ///
  /// The loop itself is [sendAttachments], shared with the share sheet — the
  /// two paths differ only in where the files came from.
  /// One-shot position → `m.location`. The permission dialog is the OS's,
  /// shown at the moment of sharing.
  Future<void> _shareLocation(Chat chat) async {
    final l10n = context.l10n;
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        showMessage(l10n.chatNoLocationPermission);
        return;
      }
      showMessage(l10n.chatGettingPosition);
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      if (!mounted || !await _staysFor(chat) || !mounted) return;
      await ref
          .read(chatRepositoryProvider)
          .sendLocation(
            _chatId,
            latitude: position.latitude,
            longitude: position.longitude,
            via: chat.sendNetwork,
          );
    } on Object catch (error) {
      debugPrint('weft: share location failed: $error');
      if (mounted) showMessage(l10n.chatPositionFailed);
    }
  }

  Future<void> _respondInvite(
    WeftMessage message,
    CalendarReply reply,
    DateTime? proposedStart,
  ) async {
    final invite = message.calendarInvite!;
    // The sender adopting a proposed time is not an *answer* — it is the
    // invitation moved, sent as an edit so its uid stays and every calendar
    // entry made from it moves along.
    if (message.isOwn && proposedStart != null) {
      final end = invite.end;
      await _run(
        () => ref
            .read(chatRepositoryProvider)
            .editCalendarInvite(
              message.roomId,
              message.eventId,
              title: invite.title,
              start: proposedStart,
              end: end == null
                  ? null
                  : proposedStart.add(end.difference(invite.start)),
            ),
      );
      return;
    }

    // An invitation from across a bridge gets its answer back as text, in
    // the replier's language; the emoji and the quoted line are what a
    // Sennit on the other side reads.
    final l10n = context.l10n;
    String? bridgedText;
    if (invite.uid.startsWith('bridged-')) {
      final mark = kBridgedReplyMarks.entries
          .firstWhere((entry) => entry.value == reply)
          .key;
      final word = switch (reply) {
        CalendarReply.accepted => l10n.chatInviteBridgedAccepted,
        CalendarReply.declined => l10n.chatInviteBridgedDeclined,
        CalendarReply.reschedule =>
          proposedStart == null
              ? l10n.chatInviteAnotherTime
              : l10n.chatInviteBridgedProposing(
                  bridgedCalendarTime(proposedStart),
                ),
      };
      bridgedText = '$mark $word: ${_bridgedLine(invite)}';
    }

    final sent = await _run(
      () => ref
          .read(chatRepositoryProvider)
          .respondCalendarInvite(
            message.roomId,
            message.eventId,
            reply: reply,
            proposedStart: proposedStart,
            bridgedText: bridgedText,
          ),
    );
    if (!sent) return;
    switch (reply) {
      // Accepting means it goes in the calendar — that is what accept *is*.
      case CalendarReply.accepted:
        await _saveInvite(invite);
      // Declining after accepting takes it out again.
      case CalendarReply.declined:
        try {
          await ref.read(inviteCalendarProvider)?.remove(invite);
        } on Object catch (error) {
          debugPrint('weft: declined invitation stays in calendar: $error');
        }
        if (mounted) setState(() {});
      case CalendarReply.reschedule:
        break;
    }
    // Sennit's own calendar on the phone shows open invitations only: an
    // accepted one is in the user's calendar now, a declined one nowhere.
    try {
      final mirror = ref.read(calendarMirrorProvider);
      if (reply == CalendarReply.declined) {
        await mirror?.noteDeclined(invite);
      } else {
        await mirror?.sync();
      }
    } on Object catch (error) {
      debugPrint('weft: Sennit calendar not updated: $error');
    }
  }

  Future<void> _createCalendarInvite(Chat chat) async {
    final title = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.chatProposeCalendarTitle),
        content: TextField(
          controller: title,
          inputFormatters: const [TabMovesFocusFormatter()],
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: context.l10n.chatProposeCalendarLabel,
            hintText: context.l10n.chatProposeCalendarHint,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.chatPickATime),
          ),
        ],
      ),
    );
    Future<void>.delayed(const Duration(seconds: 1), title.dispose);
    if (confirmed != true || title.text.trim().isEmpty || !mounted) return;

    // The user's own calendar in view, so an invitation is not sent for a time
    // they are already busy.
    final when = await pickInviteTime(context, ref, from: DateTime.now());
    if (when == null || !mounted) return;
    if (!await _staysFor(chat) || !mounted) return;

    await _run(
      () => ref
          .read(chatRepositoryProvider)
          .sendCalendarInvite(
            _chatId,
            title: title.text.trim(),
            start: when,
            via: chat.sendNetwork,
          ),
    );
  }

  Future<void> _createPoll(Chat chat, PollSupport support) async {
    final draft = await showDialog<PollDraft>(
      context: context,
      builder: (context) => PollComposerDialog(support: support),
    );
    if (draft == null || !mounted) return;
    if (!await _staysFor(chat) || !mounted) return;
    await _run(
      () => ref
          .read(chatRepositoryProvider)
          .createPoll(
            _chatId,
            question: draft.question,
            options: draft.options,
            via: chat.sendNetwork,
            multipleChoice: draft.multipleChoice,
            undisclosed: draft.undisclosed,
          ),
    );
  }

  /// Closes the reader's own poll, once they have said so: nobody can vote
  /// again afterwards, and there is no reopening.
  Future<void> _endPoll(WeftMessage message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.chatPollEndConfirmTitle),
        content: Text(context.l10n.chatPollEndConfirmBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.chatPollEnd),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final fallback = context.l10n.chatPollEndedFallback;
    await _run(
      () => ref
          .read(chatRepositoryProvider)
          .endPoll(message.roomId, message.eventId, fallback: fallback),
    );
  }

  /// The preview sheet, with the upload started underneath it.
  ///
  /// The user spends the sheet's time choosing and writing a caption, which is
  /// often as long as the upload takes, so the files start going up as soon
  /// as it opens — where "Prefetch media" allows it for this network. What
  /// the user removes, or the whole lot when they back out, is discarded and
  /// its event never sent.
  Future<ConfirmedAttachments?> _confirmAttachments(
    Chat chat,
    List<AttachmentSource> sources,
  ) async {
    final repository = ref.read(chatRepositoryProvider);
    final preparer = repository is AttachmentPreparer
        ? repository as AttachmentPreparer
        : null;
    final prefetcher = ref.read(chatPrefetcherProvider);
    final chatId = _chatId;
    // As the sheet holds them now: another quality makes new ones of them.
    var current = sources;
    var early = false;
    var open = true;
    if (preparer != null && prefetcher != null) {
      unawaited(() async {
        // Asked after the sheet is up: the network and the battery take a
        // moment, and the sheet must not wait for them.
        if (await prefetcher.allowed() && open) {
          early = true;
          preparer.prepareAttachments(chatId, current);
        }
      }());
    }
    final confirmed = await showAttachmentPreviewSheet(
      context,
      chat: chat,
      sources: sources,
      onPickNetwork: _pickNetwork,
      onSourcesChanged: (before, after) {
        final next = Map<AttachmentSource, AttachmentSource>.identity()
          ..addAll(Map.fromIterables(before, after));
        current = [for (final source in current) next[source] ?? source];
        preparer?.discardPreparedAttachments(before);
        if (early) preparer?.prepareAttachments(chatId, after);
      },
    );
    open = false;
    final kept = confirmed?.sources ?? const <AttachmentSource>[];
    final dropped = [
      for (final source in current)
        if (!kept.any((k) => identical(k, source))) source,
    ];
    preparer?.discardPreparedAttachments(dropped);
    if (repository case final MediaSender sender) {
      sender.releaseAttachments(dropped);
    }
    return confirmed;
  }

  Future<void> _sendAttachments(
    Chat chat,
    ConfirmedAttachments confirmed,
  ) async {
    final sources = confirmed.sources;
    final repository = ref.read(chatRepositoryProvider);
    if (_stillFor(chat) == null) {
      // What is on its way up already was for the other rooms.
      if (repository case final AttachmentPreparer preparer) {
        preparer.discardPreparedAttachments(sources);
      }
      if (!await _staysFor(chat)) {
        if (repository case final MediaSender sender) {
          sender.releaseAttachments(sources);
        }
        return;
      }
      if (!mounted) return;
    }
    final problems = await sendAttachments(
      context.l10n,
      repository,
      _chatId,
      sources,
      caption: confirmed.caption,
    );
    // Deleted once their uploads are over.
    if (repository case final MediaSender sender) {
      sender.releaseAttachments(sources);
    }
    if (problems.length < sources.length) _noteSend();
    if (problems.isNotEmpty) showMessage(problems.join('\n'));
  }

  /// Reports something to the user, in both channels.
  ///
  /// [showWeftMessage] rather than a bare `SnackBar`: every string that reaches
  /// here is the only report of an operation that failed, and a bar that sets
  /// no live region and vanishes on a timer is not a report a screen-reader
  /// user ever receives.
  /// The quick message sheet, then the draft.
  ///
  /// Pro first: the row is badged in a build that charges, and a tap on it
  /// goes to the Pro screen rather than to a sheet whose every row would fail.
  Future<void> _pickQuickMessage(Chat chat) async {
    if (!ref.read(proControllerProvider).unlocks(ProFeature.aiReplies)) {
      pushProScreen(context);
      return;
    }
    final picked = await showQuickMessageSheet(
      context,
      ref.read(quickMessagesProvider),
      onEdit: () {
        if (!mounted) return;
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const QuickMessagesScreen()),
        );
      },
    );
    if (picked == null || !mounted) return;
    await _writeQuickMessage(chat, picked);
  }

  /// Asks the user's model for [message] and puts the answer into the
  /// composer — never sends it.
  ///
  /// The conversation leaves the device here, on the tap, and no sooner: the
  /// last [kQuickMessageContextMessages] lines of it, for the language, the
  /// name, and what the occasion is.
  Future<void> _writeQuickMessage(Chat chat, QuickMessage message) async {
    final l10n = context.l10n;
    final endpoint = ref.read(autoReplyEndpointProvider);
    if (endpoint == null) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.quickMessageNoEndpoint(l10n.settingsEndpointsTitle),
            ),
            action: SnackBarAction(
              label: l10n.quickMessageSetUp,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const EndpointsScreen(),
                ),
              ),
            ),
          ),
        );
      return;
    }

    final generation = ++_quickGeneration;
    _cancelQuickRequest();
    final cancel = _quickCancel = Completer<void>();
    final title = l10n.quickMessageTitle(message);
    setState(
      () => _quick = _QuickDraft(
        message: message,
        title: title,
        busy: true,
        written: _quick?.written,
      ),
    );

    // The newest pictures, read by the same AI, so "what do you think?"
    // under a photo is answered about the photo. A short wait at most.
    final images = ref.read(imageReaderProvider);
    await images.readRecent(_view.messages, wait: kImageReadWait);
    // And the newest voice notes, so "what do you think?" under one is
    // answered about what was said.
    final heard = await heardMessages(
      ref.read(transcriptionServiceProvider),
      _view.messages,
    );
    if (!mounted || generation != _quickGeneration || cancel.isCompleted) {
      return;
    }

    final room = endpoint.budget.forFeature(AiFeature.quickMessage);
    final transcript = recentConversationTranscript(
      heard,
      maxMessages: room.maxMessages,
      maxChars: room.transcriptChars,
      seen: images.textOf,
    );
    ref.read(usageStatsProvider).aiUsed(AiUsage.quickMessage);
    final draft = await composeQuickMessage(
      baseUrl: endpoint.baseUrl,
      model: endpoint.model,
      apiKey: endpoint.apiKey,
      budget: endpoint.budget,
      instruction: message.effectivePrompt,
      transcript: transcript,
      language: replyLanguage(
        transcript,
        fallback: Localizations.localeOf(context).languageCode,
      ),
      recipient: chat.isGroup ? null : _quickRecipient(chat),
      groupName: chat.isGroup ? chat.title : null,
      memory: ref.read(aiMemoryForPromptProvider)(chat, _view.messages),
      client: ref.read(quickMessageClientProvider),
      cancel: cancel.future,
    );
    if (identical(_quickCancel, cancel)) _quickCancel = null;
    if (!mounted || generation != _quickGeneration) return;

    final text = draft.text;
    if (text == null) {
      final written = _quick?.written;
      setState(
        () => _quick = written == null
            ? null
            : _QuickDraft(message: message, title: title, written: written),
      );
      showMessage(
        l10n.quickMessageFailed(l10n.autoReplyOutcome(draft.outcome)),
      );
      return;
    }

    // Over the previous draft, or into an empty composer; after anything the
    // user typed themselves, which is theirs and is not replaced.
    final current = composer.text.trimRight();
    final previous = _quick?.written;
    final next = current.isEmpty || current == previous?.trimRight()
        ? text
        : '$current $text';
    setState(
      () => _quick = _QuickDraft(message: message, title: title, written: next),
    );
    composer.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    composerFocus.requestFocus();
  }

  /// The first name of whoever a one-to-one chat is with: the chat's own name
  /// when it is a person's, else the name they last wrote under — a chat
  /// titled with a phone number still has a sender with a name.
  String? _quickRecipient(Chat chat) {
    final fromTitle = firstNameOf(chat.title);
    if (fromTitle != null) return fromTitle;
    for (final m in _view.messages) {
      if (!m.isOwn && !m.isBridgeNotice && !m.isNetworkNotice) {
        final name = firstNameOf(m.senderName);
        if (name != null) return name;
      }
    }
    return null;
  }

  void _dismissQuickMessage() {
    _quickGeneration++;
    _cancelQuickRequest();
    setState(() => _quick = null);
  }

  void _cancelQuickRequest() {
    final cancel = _quickCancel;
    _quickCancel = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  /// The composer's AI button, or null where it is switched off. Not while
  /// editing a sent message: a reply to the chat is not what an edit is.
  Widget? _aiButton(Chat chat) {
    final state = ref.watch(aiComposerStateProvider);
    if (state == AiComposerState.hidden ||
        // There is nobody to answer.
        chat.isNoteToSelf ||
        composerContext?.mode == ComposerMode.edit) {
      return null;
    }
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: composer,
      builder: (context, value, _) => AiReplyButton(
        state: state,
        busy: _aiDraft?.busy ?? false,
        hasText: value.text.trim().isNotEmpty,
        compact: context.isMac,
        onWrite: (mode) => unawaited(_writeReply(chat, mode)),
        onCancel: _dismissAiDraft,
      ),
    );
  }

  /// Asks for the reply chips for the newest message, once per message, when
  /// it is someone else's and the user has not answered it: an answer is only
  /// wanted to what they said. See [replyChipsTarget].
  void _maybeSuggestReplies(Chat chat) {
    if (widget.preview || widget.threadRootId != null) return;
    if (chat.isNoteToSelf) return;
    final rooms = chat.roomIds.toSet();
    // The open timeline can still be the one from before the chat was merged
    // or taken apart, which reopens a moment later.
    final messages = [
      for (final m in _view.messages)
        if (rooms.contains(m.roomId)) m,
    ];
    final id = replyChipsTarget(
      messages,
      // A photo is something to answer too: what is in it is read below.
      answerable: (m) => messageWords(m) != null || ImageReader.readable(m),
      answered: chat.lastMessage?.isOwn ?? false,
    );
    // What was suggested or is being written for other rooms is not for this
    // chat, though its last message is the same.
    final madeOf = (rooms.toList()..sort()).join(' ');
    final target = id == null ? null : '$id $madeOf';
    if (_aiRooms != null && _aiRooms != madeOf && (_aiDraft?.busy ?? false)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (_aiDraft?.busy ?? false)) _dismissAiDraft();
      });
    }
    _aiRooms = madeOf;
    if (target == _aiChipsFor) return;
    _aiChipsFor = target;
    if (_aiChips.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _aiChips = const []);
      });
    }
    if (id == null || !ref.read(aiComposerChipsProvider)) return;
    unawaited(() async {
      // Past this build: the reader reads providers a build may not touch.
      await null;
      if (!mounted || _aiChipsFor != target) return;
      final images = ref.read(imageReaderProvider);
      await images.readRecent(messages, wait: kImageReadWait);
      if (!mounted || _aiChipsFor != target) return;
      final heard = await heardMessages(
        ref.read(transcriptionServiceProvider),
        messages,
      );
      if (!mounted || _aiChipsFor != target) return;
      final transcript = recentConversationTranscript(
        heard,
        maxMessages: kAiContextMessages,
        maxChars: kLlmMinTranscriptChars,
        placeholders: true,
        seen: images.textOf,
      );
      final replies = await ref
          .read(replyDrafterProvider)
          .suggest(chat.id, chat.title, transcript);
      if (!mounted || _aiChipsFor != target || replies.isEmpty) return;
      setState(() => _aiChips = replies);
    }());
  }

  /// A chip's words into the field, unsent.
  void _pickAiChip(String reply) {
    composer.value = TextEditingValue(
      text: reply,
      selection: TextSelection.collapsed(offset: reply.length),
    );
    setState(() => _aiChips = const []);
    composerFocus.requestFocus();
  }

  /// Asks the user's model for a reply draft and writes it into the composer
  /// as it comes — never sends it.
  ///
  /// With the field empty it writes the reply; with text in it, the text is
  /// what the reply starts from, or a note on what to say — and the rewrites
  /// work on it. What the field held first is kept for Undo. The
  /// conversation leaves the device here, on the tap, and no sooner.
  Future<void> _writeReply(
    Chat chat,
    ReplyDraftMode mode, {
    bool regenerate = false,
  }) async {
    final l10n = context.l10n;
    switch (ref.read(aiComposerStateProvider)) {
      case AiComposerState.hidden:
        return;
      case AiComposerState.locked:
        pushProScreen(context);
        return;
      case AiComposerState.noProvider:
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                l10n.aiReplyNoEndpoint(l10n.settingsEndpointsTitle),
              ),
              action: SnackBarAction(
                label: l10n.quickMessageSetUp,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const EndpointsScreen(),
                  ),
                ),
              ),
            ),
          );
        return;
      case AiComposerState.ready:
        break;
    }

    // Asked again over its own untouched draft — the bar's Regenerate, or
    // the button tapped once more — it starts from what it started from.
    final previous = _aiDraft;
    final current = composer.text;
    final untouched =
        previous != null &&
        !previous.busy &&
        current.trimRight() == previous.written?.trimRight();
    final again = regenerate || (untouched && mode == ReplyDraftMode.reply);
    final before = again && previous != null ? previous.before : current;
    final typed = again && previous != null ? previous.typed : current;

    final generation = ++_aiGeneration;
    _cancelAiRequest();
    final cancel = _aiCancel = Completer<void>();
    setState(() {
      _aiChips = const [];
      _aiDraft = _AiDraft(
        mode: again && previous != null ? previous.mode : mode,
        typed: typed,
        before: before,
        busy: true,
      );
    });
    final images = ref.read(imageReaderProvider);
    final rooms = chat.roomIds.toSet();
    final messages = [
      for (final m in _view.messages)
        if (rooms.contains(m.roomId)) m,
    ];
    await images.readRecent(messages, wait: kImageReadWait);
    final heard = await heardMessages(
      ref.read(transcriptionServiceProvider),
      messages,
    );
    if (!mounted || generation != _aiGeneration || cancel.isCompleted) return;
    final job = ReplyDraftJob(
      chatId: chat.id,
      mode: _aiDraft!.mode,
      transcript: recentConversationTranscript(
        heard,
        maxMessages: kAiContextMessages * 4,
        maxChars: kLlmMinTranscriptChars * 8,
        placeholders: true,
        seen: images.textOf,
      ),
      language: Localizations.localeOf(context).languageCode,
      typed: typed,
      recipient: chat.isGroup ? null : _quickRecipient(chat),
      groupName: chat.isGroup ? chat.title : null,
    );
    ref.read(usageStatsProvider).aiUsed(AiUsage.quickMessage);
    final draft = await ref
        .read(replyDrafterProvider)
        .draft(
          job,
          cancel: cancel.future,
          onPartial: (partial) {
            if (!mounted || generation != _aiGeneration) return;
            composer.value = TextEditingValue(
              text: partial,
              selection: TextSelection.collapsed(offset: partial.length),
            );
          },
        );
    if (identical(_aiCancel, cancel)) _aiCancel = null;
    if (!mounted || generation != _aiGeneration) return;

    final text = draft.text;
    if (text == null) {
      _restoreComposer(before);
      setState(() => _aiDraft = null);
      showMessage(l10n.aiReplyFailed(l10n.autoReplyOutcome(draft.outcome)));
      return;
    }
    setState(() => _aiDraft = _aiDraft!.withText(text));
    composer.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    composerFocus.requestFocus();
  }

  /// Cancel while writing puts back what the field held; Close after keeps
  /// the draft and only puts the bar away.
  void _dismissAiDraft() {
    final draft = _aiDraft;
    _aiGeneration++;
    _cancelAiRequest();
    if (draft != null && draft.busy) _restoreComposer(draft.before);
    setState(() => _aiDraft = null);
  }

  void _undoAiDraft() {
    final draft = _aiDraft;
    if (draft == null) return;
    _restoreComposer(draft.before);
    setState(() => _aiDraft = null);
  }

  void _restoreComposer(String text) {
    composer.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _cancelAiRequest() {
    final cancel = _aiCancel;
    _aiCancel = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }
}

/// Sender id on an upload's stand-in message.
///
/// Never rendered: the echo is always the user's own, so the bubble draws it on
/// the own side with no sender line. It exists because [WeftMessage] requires an
/// id, and inventing a plausible-looking Matrix user id here would be a value
/// something downstream could one day believe.
const String _localSenderId = 'local:self';

/// The bar over one open thread.
///
/// Deliberately plain next to [_ChatAppBar]. The room's bar carries a call
/// button, a search and the contact's face, and each of those is about the
/// conversation rather than about the topic being read — a call started from
/// inside "Bugs" reaches the whole group, which is not what the button appears
/// to offer from there. What a thread needs is its name, where it lives, and a
/// way back out.
class _ThreadAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _ThreadAppBar({required this.chat, this.title, this.sign});

  final Chat chat;

  /// As [_ChatAppBar.sign].
  final Widget? sign;

  /// The bridge's name for the topic, or the root's own words. Null while the
  /// root is still paginating in, where the generic word is the honest answer —
  /// a bar that said nothing at all would look like a screen that failed.
  final String? title;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    // One node, marked as the heading. "Bugs" and "in Design Team" read as
    // two unrelated fragments when a reader lands on them separately.
    final heading = MergeSemantics(
      child: Semantics(
        header: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title ?? context.l10n.threadTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              context.l10n.threadInChat(chat.title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
    if (ChatBarShell.floats(context)) {
      return ChatBarPills(
        leading: const BackButton(),
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: WeftSpace.lg,
            end: sign == null ? WeftSpace.lg : 0,
          ),
          child: Row(
            children: [
              Expanded(child: heading),
              ?sign,
            ],
          ),
        ),
      );
    }
    // Pushed over the whole window: on a Mac the back arrow has to start
    // where the traffic lights stop.
    return WeftAppBar(
      backgroundColor: context.colors.surfaceContainerLowest,
      title: heading,
      actions: [?sign],
    );
  }
}

/// Who is typing in a conversation, whether its peer is online, and when
/// they were last seen.
@immutable
class _Presence {
  const _Presence({this.typing = const [], this.online = false, this.lastSeen});

  final List<String> typing;
  final bool online;
  final DateTime? lastSeen;
}

/// The conversation's bar, redrawn on its own when [presence] changes.
///
/// "typing…" and the online dot are the only parts of the screen that follow
/// someone else's keyboard, so they are the only part that rebuilds for it.
class _LiveChatAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _LiveChatAppBar({
    required this.presence,
    required this.mac,
    required this.builder,
  });

  final ValueListenable<_Presence> presence;

  /// As [_ChatAppBar.mac]; the height has to be known without a build.
  final bool mac;

  final _ChatAppBar Function(_Presence presence) builder;

  @override
  Size get preferredSize =>
      Size.fromHeight(mac ? MacMetrics.toolbarHeight : 64);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<_Presence>(
    valueListenable: presence,
    builder: (context, presence, _) => builder(presence),
  );
}

class _ChatAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _ChatAppBar({
    required this.chat,
    required this.mac,
    this.typing = const [],
    this.online = false,
    this.lastSeen,
    this.preview = false,
    this.onSearch,
    this.onMerge,
    this.sign,
  });

  /// The sign that a device in here is unverified; null while none is.
  final Widget? sign;

  /// A preview's bar names the conversation and offers nothing: a peek that
  /// can start a call is not a peek.
  final bool preview;

  /// Turns the bar into this conversation's search.
  final VoidCallback? onSearch;

  /// Null where there is nobody to merge: a group, a bot, a note to self.
  final VoidCallback? onMerge;

  final Chat chat;

  /// Whether to draw the desktop's toolbar instead of a Material app bar.
  ///
  /// Passed in rather than read from the context because [preferredSize] is
  /// consulted without one, and a bar that reports 64 and draws 52 leaves a
  /// gap the conversation scrolls into.
  final bool mac;

  /// Names currently typing. Non-empty replaces the subtitle — "typing…" is
  /// the most current thing that can be said about a conversation.
  final List<String> typing;

  /// Whether the DM partner is online, where presence reaches this side.
  final bool online;

  /// When the DM partner was last active, where presence reaches this side.
  /// Shown only while they are not [online].
  final DateTime? lastSeen;

  @override
  Size get preferredSize =>
      Size.fromHeight(mac ? MacMetrics.toolbarHeight : 64);

  /// Who this conversation is with: the contact profile, with what has been
  /// shared in it.
  void _openProfile(BuildContext context) => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ContactProfileScreen(chatId: chat.id, onSearch: onSearch),
      ),
    ),
  );

  /// One toolbar verb, in whichever button this surface uses.
  Widget _action({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) => ChatBarAction(
    mac: mac,
    icon: icon,
    tooltip: tooltip,
    onPressed: onPressed,
  );

  @override
  Widget build(BuildContext context) {
    if (mac) return _macBar(context);
    // The name comes first. On a narrow phone, at a large text size, four
    // buttons beside a face left it one letter and an ellipsis; so the bar
    // tightens around the face and folds its rarer verbs into the menu until
    // the name has room to be read.
    return Consumer(
      builder: (context, ref, _) => LayoutBuilder(
        builder: (context, constraints) {
          final canBlock = _canBlock(ref);
          final hasLeading =
              ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
          final layout = preview
              ? (folded: const <ChatBarVerb>{}, tight: false)
              : ChatBarShell.floats(context) &&
                    constraints.maxWidth < kChatBarRoomy
              // The pill is for who it is; what else there is to do is in
              // its menu.
              ? (folded: ChatBarVerb.values.toSet(), tight: true)
              : chatBarLayout(
                  width: constraints.maxWidth - ChatBarShell.overhead(context),
                  hasLeading: hasLeading,
                  // Mute lives in the menu, so there always is one.
                  hasMenuAnyway: true,
                  hasSign: sign != null,
                  minTitleWidth: chatBarMinTitleWidth(
                    MediaQuery.textScalerOf(context),
                    context.text.titleMedium?.fontSize ?? 16,
                  ),
                );
          final call = preview ? null : _call(context, ref);
          return _phoneBar(
            context,
            call: call,
            face:
                sign == null ||
                chatBarHasFace(
                  width: constraints.maxWidth - ChatBarShell.overhead(context),
                  hasLeading: hasLeading,
                  buttons: (call == null ? 0 : 1) + (preview ? 0 : 1),
                  scaler: MediaQuery.textScalerOf(context),
                  fontSize: context.text.titleMedium?.fontSize ?? 16,
                ),
            layout: layout,
            canBlock: canBlock,
            hasLeading: hasLeading,
          );
        },
      ),
    );
  }

  /// Whether the menu offers Block: one person to block, and a way to.
  bool _canBlock(WidgetRef ref) =>
      !preview &&
      chatCanBeBlocked(chat) &&
      ref.watch(personBlockerProvider) != null;

  /// The call, where there is somebody to call.
  Widget? _call(BuildContext context, WidgetRef ref) =>
      switch (chatCallAction(context, ref, chat)) {
        final call? => _action(
          tooltip: call.tooltip,
          icon: call.icon,
          onPressed: call.onPressed,
        ),
        null => null,
      };

  Widget _phoneBar(
    BuildContext context, {
    required Widget? call,
    required bool face,
    required ChatBarLayout layout,
    required bool canBlock,
    required bool hasLeading,
  }) {
    return ChatBarShell(
      mac: false,
      tight: layout.tight,
      hasLeading: hasLeading,
      avatar: _avatar,
      name: _ChatBarName(
        chat: chat,
        nameKey: const ValueKey('chat-bar-title'),
        style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
      ),
      subtitle: _subtitle(context),
      openHint: context.l10n.chatContactDetails,
      onOpen: preview ? null : () => _openProfile(context),
      sign: sign,
      face: face,
      call: call,
      actions: _actions(context, folded: layout.folded, canBlock: canBlock),
    );
  }

  Widget _avatar(double size) => Consumer(
    builder: (context, ref, _) => WeftAvatar(
      label: chat.title,
      imageUrl: chat.avatarUrl,
      imageHeaders: ref.watch(mediaHeadersProvider),
      networks: chat.networks,
      bridge: chat.soleBridge,
      // The dot, not only the word. "· online" in 11pt under a name is true
      // and unreadable; the mark on the face is the one every messenger uses
      // and the one anyone actually notices.
      online: online,
      size: size,
      shape: mac ? null : context.design.bar.avatarShape,
      // The lines beside it already say all of this.
      semanticsLabel: '',
    ),
  );

  /// The line under the name, on either bar.
  ({String text, Color color, bool strong}) _subtitle(
    BuildContext context,
  ) => switch ((typing.isNotEmpty, chat.isMerged)) {
    (true, _) => (
      text: chat.isGroup
          ? context.l10n.chatTypingNames(
              typing.join(context.l10n.listSeparator),
              typing.length,
            )
          : context.l10n.chatTypingShort,
      color: context.colors.primary,
      strong: true,
    ),
    // How many, where the bar has no room for which: the lines between the
    // messages name them, and so does the profile.
    (_, true) when !mac && context.design.bar.countsNetworks => (
      text: _withOnline(
        context,
        context.l10n.chatNetworkCount(chat.inboxNetworks.length),
        online: online,
      ),
      color: online ? context.palette.online : context.colors.onSurfaceVariant,
      strong: online,
    ),
    (_, true) => (
      text: _withOnline(
        context,
        context.l10n.chatMergedNetworks(
          chat.inboxNetworks
              .map((n) => n.label)
              .join(context.l10n.listSeparator),
        ),
        online: online,
      ),
      color: context.palette.mergedAccent,
      strong: true,
    ),
    _ => (
      text: _withOnline(context, _networkLine(context), online: online),
      color: online ? context.palette.online : context.colors.onSurfaceVariant,
      strong: online,
    ),
  };

  /// The conversation's verbs. Shared by both bars — a call is a call, and the
  /// only thing the surface changes is which button shape draws it.
  List<Widget> _actions(
    BuildContext context, {
    Set<ChatBarVerb> folded = const {},
    bool? canBlock,
  }) => preview
      ? const []
      : [
          if (mac)
            Consumer(
              builder: (context, ref, _) =>
                  _call(context, ref) ?? const SizedBox.shrink(),
            ),
          if (!folded.contains(ChatBarVerb.merge) && onMerge != null)
            _action(
              tooltip: context.l10n.chatMergeWith,
              icon: Icons.merge_rounded,
              onPressed: onMerge,
            ),
          // Within this conversation; search across every chat is on the
          // inbox.
          if (!folded.contains(ChatBarVerb.search))
            _action(
              tooltip: context.l10n.chatSearch,
              icon: Icons.search_rounded,
              onPressed: onSearch,
            ),
          // The verbs that are not worth a button of their own: Mute, Block
          // where there is one person to block, and on a narrow bar whatever
          // did not fit beside the name.
          Consumer(
            builder: (context, ref, _) {
              final block = canBlock ?? _canBlock(ref);
              return Builder(
                builder: (button) => _action(
                  tooltip: context.l10n.commonMore,
                  icon: mac ? Icons.more_horiz_rounded : Icons.more_vert,
                  onPressed: () => unawaited(
                    _openMenu(button, ref, folded: folded, canBlock: block),
                  ),
                ),
              );
            },
          ),
        ];

  /// The overflow menu, under the button that opened it.
  Future<void> _openMenu(
    BuildContext button,
    WidgetRef ref, {
    required Set<ChatBarVerb> folded,
    required bool canBlock,
  }) async {
    // Read when the menu opens, from both places a mute can live, so a chat
    // muted for an hour from a notification offers Unmute here too.
    final muted = isChatMuted(ref, chat);
    WeftMenuEntry<String> item(
      String value,
      IconData icon,
      String label, {
      bool destructive = false,
    }) => WeftMenuEntry(
      key: ValueKey('chat-menu-$value'),
      value: value,
      icon: icon,
      label: label,
      destructive: destructive,
    );
    final choice = await showWeftMenu<String>(
      button,
      anchor: weftMenuAnchor(button),
      groups: [
        [
          if (folded.contains(ChatBarVerb.search) && onSearch != null)
            item('search', Icons.search_rounded, button.l10n.chatSearch),
          if (folded.contains(ChatBarVerb.merge) && onMerge != null)
            item('merge', Icons.merge_rounded, button.l10n.chatMergeWith),
          // The inbox and the profile could mute a chat; the chat itself,
          // where the noise is, could not.
          if (muted)
            item(
              'unmute',
              Icons.notifications_active_outlined,
              button.l10n.commonUnmute,
            )
          else
            // "Mute…": the ellipsis says a choice of how long follows.
            item(
              'mute',
              Icons.notifications_off_outlined,
              button.l10n.inboxMenuMuteFor,
            ),
          if (canBlock)
            item(
              'block',
              Icons.block_rounded,
              button.l10n.blockAction,
              destructive: true,
            ),
        ],
      ],
    );
    if (!button.mounted) return;
    switch (choice) {
      case 'search':
        onSearch?.call();
      case 'merge':
        onMerge?.call();
      case 'mute':
        await chooseAndMute(button, ref, [chat.id]);
      case 'unmute':
        await unmuteChatEverywhere(ref, chat.id, onServer: chat.muted);
      case 'block':
        await blockAndClose(button, ref, chat.id);
    }
  }

  /// The network, and for a group how many people are in it — the user
  /// included, the bridge's bot not — once the server has said.
  String _networkLine(BuildContext context) {
    if (chat.isNoteToSelf) return context.l10n.noteToSelfOnlyYou;
    final network = chat.inboxNetworks.firstOrNull?.label ?? '';
    final peers = chat.participantCount;
    if (!chat.isGroup || peers == null) return network;
    return context.l10n.chatGroupSubtitle(network, peers + 1);
  }

  /// Adds " · online", or " · last seen …" when they are not, to whatever the
  /// subtitle line already said.
  ///
  /// Its own function rather than an interpolation at each site because the
  /// separator is part of the sentence: a language that joins clauses differently
  /// changes it once, here, for both the phone's bar and the Mac's toolbar.
  String _withOnline(
    BuildContext context,
    String subtitle, {
    required bool online,
  }) {
    if (online) return context.l10n.chatSubtitleOnline(subtitle);
    final seen = lastSeen;
    if (seen == null) return subtitle;
    return context.l10n.chatSubtitleLastSeen(
      subtitle,
      formatLastSeen(seen, now: DateTime.now()),
    );
  }

  Widget _macBar(BuildContext context) => ChatBarShell(
    mac: true,
    avatar: _avatar,
    name: _ChatBarName(chat: chat, style: context.text.titleSmall),
    subtitle: _subtitle(context),
    openHint: context.l10n.chatContactDetails,
    onOpen: preview ? null : () => _openProfile(context),
    sign: sign,
    actions: _actions(context),
  );
}

/// The conversation's name in its bar, followed by the inbox row's bell-off
/// glyph while the chat is muted.
///
/// Muting from inside a chat left no trace in it: the menu was the only place
/// that knew, so a reader who came back to a group that had gone quiet could
/// not tell from the screen they were on why. Watches both places a mute can
/// live — the homeserver's push rule and a timed mute on this device — and
/// drops the glyph the moment a timed mute lapses.
class _ChatBarName extends ConsumerWidget {
  const _ChatBarName({required this.chat, required this.style, this.nameKey});

  final Chat chat;
  final TextStyle? style;

  /// The key on the name's own [Text], for tests that measure it.
  final Key? nameKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = Text(
      chat.title,
      key: nameKey,
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final muted = chat.muted || ref.watch(policyMutedProvider(chat.id));
    if (!muted) return name;
    // A timed mute names its end ("Muted until 15:30") to the tooltip and the
    // screen reader alike; one with no end is just "muted".
    final until = chat.muted ? null : ref.watch(timedMuteEndProvider(chat.id));
    final label = until == null
        ? context.l10n.chatTileMuted
        : mutedUntilLabel(context.l10n, until);
    // Grows with the name, as far as the bar lets the name grow, so the glyph
    // still reads as part of the title line at a large text size.
    final size = MediaQuery.textScalerOf(context)
        .clamp(maxScaleFactor: chatBarTitleMaxScale)
        .scale((style?.fontSize ?? 16) * 0.9);
    return Row(
      key: const ValueKey('chat-bar-muted'),
      mainAxisSize: MainAxisSize.min,
      children: [
        // The name gives way first: it ellipsises, the glyph stays whole.
        Flexible(child: name),
        const SizedBox(width: WeftSpace.xs),
        // The heading says "muted" through the icon's label; the tooltip is
        // for a sighted reader who does not know the pictogram.
        Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: Icon(
            Icons.notifications_off_rounded,
            size: size,
            color: context.colors.onSurfaceVariant,
            semanticLabel: label,
          ),
        ),
      ],
    );
  }
}

/// Whose chat is being looked at. The bar has the name they chose and may cut
/// off the rest; this has room for all of it.
class _SingleChatLine extends StatelessWidget {
  const _SingleChatLine(this.chat);

  final SingleChat chat;

  @override
  Widget build(BuildContext context) => ChatReadingColumn(
    enabled: context.isMac,
    child: WeftNoticeCard(
      padding: const EdgeInsets.all(WeftSpace.md),
      child: MergeSemantics(
        child: Row(
          children: [
            NetworkGlyph(network: chat.network, size: 20, semanticsLabel: ''),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: Text(
                networkAddress(chat.network, chat.address),
                style: context.text.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// In place of a blocked person's message: that one is here, and a tap to
/// read it.
class _BlockedMessage extends StatelessWidget {
  const _BlockedMessage({required this.onShow});

  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = context.colors.onSurfaceVariant;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: WeftSpace.xs),
        child: Semantics(
          button: true,
          label: l10n.blockedMessage,
          hint: l10n.blockedMessageShow,
          excludeSemantics: true,
          child: InkWell(
            onTap: onShow,
            borderRadius: WeftRadius.allMd,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: WeftSpace.md,
                vertical: WeftSpace.sm,
              ),
              decoration: BoxDecoration(
                borderRadius: WeftRadius.allMd,
                border: Border.all(color: context.palette.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.block_rounded, size: 16, color: muted),
                  const SizedBox(width: WeftSpace.sm),
                  Flexible(
                    child: Text(
                      l10n.blockedMessage,
                      style: context.text.bodyMedium?.copyWith(
                        color: muted,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                  const SizedBox(width: WeftSpace.sm),
                  Text(
                    l10n.blockedMessageShow,
                    style: context.text.labelMedium?.copyWith(
                      color: context.colors.primary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Something the chat network said in the conversation — "Your security code
/// with Ana changed", "Ana joined via invite link" — as a small centred line
/// between the messages, the way the network's own app draws it.
///
/// The words are the bridge's, as sent. Nobody can reply to or react to the
/// network, so there is no bubble to swipe or long-press; the text stays
/// selectable with the rest of the conversation.
class _NetworkNotice extends StatelessWidget {
  const _NetworkNotice({required this.body});

  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.xl,
        vertical: WeftSpace.sm,
      ),
      child: Center(
        child: Text(
          body,
          textAlign: TextAlign.center,
          style: context.text.labelSmall?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Several deleted or expired messages in a row, as one small centred line:
/// "4 messages deleted". Quiet, like the network's own lines — there is
/// nothing left in them to read, reply to or react to.
class _DeletedRunLine extends StatelessWidget {
  const _DeletedRunLine({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.xl,
        vertical: WeftSpace.sm,
      ),
      child: Center(
        child: Text(
          context.l10n.chatMessagesDeleted(count),
          textAlign: TextAlign.center,
          style: context.text.labelSmall?.copyWith(
            fontStyle: FontStyle.italic,
            color: context.colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Drag a bubble towards the reading direction to quote it — the reply
/// gesture every messenger has taught thumbs. The bubble follows the finger,
/// a reply arrow fades in behind it, and passing the threshold ticks once
/// and opens the composer in reply context; release before it and the bubble
/// springs back with nothing sent. Purely an accelerator: Reply stays on the
/// long-press sheet, which is also where switch access and screen readers
/// already find it.
/// Where the composer would be in a status broadcast, saying why it is not.
class _StatusReadOnlyBar extends StatelessWidget {
  const _StatusReadOnlyBar();

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.all(WeftSpace.md),
      child: Text(
        context.l10n.statusChatReadOnly,
        textAlign: TextAlign.center,
        style: context.text.bodySmall?.copyWith(
          color: context.colors.onSurfaceVariant,
        ),
      ),
    ),
  );
}

/// The thin strip above the composer when this chat has messages waiting to
/// send. Tapping an entry's cross cancels it; nothing draws when the outbox
/// has nothing for this conversation.
class _ScheduledSendsBar extends ConsumerWidget {
  const _ScheduledSendsBar({required this.chatId});

  final String chatId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = [
      for (final m in ref.watch(messageSchedulerProvider))
        if (m.chatId == chatId) m,
    ];
    if (pending.isEmpty) return const SizedBox.shrink();

    return ComposerStrip(
      color: context.colors.surfaceContainerHigh,
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.xs,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final message in pending)
            Row(
              children: [
                Icon(
                  Icons.schedule_send_rounded,
                  size: 16,
                  color: context.colors.onSurfaceVariant,
                ),
                const SizedBox(width: WeftSpace.sm),
                Expanded(
                  child: Text(
                    context.l10n.chatScheduledPreview(
                      message.stuck
                          ? context.l10n.broadcastStateFailed
                          : DateFormat.MMMEd().addClock().format(message.dueAt),
                      message.body,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.bodySmall,
                  ),
                ),
                NamedButton(
                  label: context.l10n.chatCancelScheduled,
                  onPressed: () => ref
                      .read(messageSchedulerProvider.notifier)
                      .cancel(message.id),
                  child: IconButton(
                    icon: const Icon(Icons.close_rounded, size: 16),
                    tooltip: context.l10n.commonCancel,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => ref
                        .read(messageSchedulerProvider.notifier)
                        .cancel(message.id),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// A reply draft in progress, or the one just put into the composer.
@immutable
class _AiDraft {
  const _AiDraft({
    required this.mode,
    required this.typed,
    required this.before,
    this.busy = false,
    this.written,
  });

  final ReplyDraftMode mode;

  /// What was in the field when it was asked for — what it starts from.
  final String typed;

  /// What Undo puts back.
  final String before;

  /// Whether the model is writing it right now.
  final bool busy;

  /// What was put into the composer.
  final String? written;

  _AiDraft withText(String text) =>
      _AiDraft(mode: mode, typed: typed, before: before, written: text);
}

/// A quick message in progress, or the one just put into the composer.
@immutable
class _QuickDraft {
  const _QuickDraft({
    required this.message,
    required this.title,
    this.busy = false,
    this.written,
  });

  final QuickMessage message;
  final String title;

  /// Whether the model is writing it right now.
  final bool busy;

  /// What was put into the composer, so a regenerated one replaces it rather
  /// than being added after it.
  final String? written;
}

/// The strip above the composer while a quick message is written, and after:
/// what is happening, a way to ask again, and a way to put it away.
///
/// A live region, so a screen reader hears "Writing…" and then "check it,
/// then send" without having to go looking — the second is the whole point
/// of the feature never sending by itself.
///
/// A wait that goes on — a local model can take minutes — shows how long it
/// has been, so a slow model does not look like a frozen app. The count is
/// left out of the live region: a screen reader announcing every second of
/// it would drown out the one change that matters.
class _QuickMessageBar extends StatefulWidget {
  const _QuickMessageBar({
    required this.draft,
    required this.onRegenerate,
    required this.onDismiss,
  });

  final _QuickDraft draft;
  final VoidCallback onRegenerate;
  final VoidCallback onDismiss;

  @override
  State<_QuickMessageBar> createState() => _QuickMessageBarState();
}

class _QuickMessageBarState extends State<_QuickMessageBar> {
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
  void didUpdateWidget(_QuickMessageBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A regenerate is a new wait, even when the bar never stopped being busy.
    if (!identical(oldWidget.draft, widget.draft)) _follow();
  }

  void _follow() {
    _tick?.cancel();
    _tick = null;
    _waited
      ..stop()
      ..reset();
    if (!widget.draft.busy) return;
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
    final draft = widget.draft;
    final l10n = context.l10n;
    final waited = _waited.elapsed;
    final label = draft.busy
        ? l10n.quickMessageWriting(draft.title)
        : l10n.quickMessageWritten(draft.title);
    return ComposerStrip(
      color: context.colors.surfaceContainerHigh,
      padding: const EdgeInsetsDirectional.only(
        start: WeftSpace.lg,
        end: WeftSpace.xs,
      ),
      child: Row(
        children: [
          if (draft.busy)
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
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.text.bodySmall,
              ),
            ),
          ),
          if (draft.busy && waited >= _countAfter)
            ExcludeSemantics(
              child: Text(
                formatCallDuration(waited)!,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          if (!draft.busy)
            TextButton.icon(
              onPressed: widget.onRegenerate,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(l10n.quickMessageRegenerate),
            ),
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 18),
            tooltip: draft.busy ? l10n.commonCancel : l10n.commonClose,
            visualDensity: VisualDensity.compact,
            onPressed: widget.onDismiss,
          ),
        ],
      ),
    );
  }
}

/// Who is writing, as the bubble under the last message.
///
/// Named in a group only. A one-to-one chat needs no name — there is only one
/// person it can be, and saying it is noise on every message.
Widget _typingBubble(
  AppL10n l10n,
  List<String> names, {
  required bool isGroup,
}) {
  final who = !isGroup || names.isEmpty
      ? null
      : switch (names.length) {
          1 => names.single,
          2 => l10n.chatTypingTwoPeople(names[0], names[1]),
          _ => l10n.chatTypingAndOthers(names[0], names.length - 1),
        };
  return WeftTypingBubble(
    who: who,
    semanticsLabel: who == null ? l10n.chatTyping : l10n.chatWhoIsTyping(who),
  );
}

/// The loaded history of one conversation, addressable by event.
///
/// Every lookup the thread makes per bubble — a reply's target, the event a
/// read receipt names, the user's newest message — was a scan of the loaded
/// list, and the list grows with every page scrolled back. A bubble in a busy
/// group made dozens of them, so the cost of drawing one message rose with the
/// number of messages loaded: the further back a reader went, the slower each
/// frame got. One pass builds this instead, when the view is replaced.
/// Each drawn message's position, by event id.
class _RowIndex {
  _RowIndex(this.messages)
    : _byEventId = {
        for (var i = 0; i < messages.length; i++) messages[i].eventId: i,
      },
      newestOwnEventId = messages
          .where((message) => message.isOwn)
          .firstOrNull
          ?.eventId;

  final List<WeftMessage> messages;
  final Map<String, int> _byEventId;

  /// The newest message the local user sent among the rows drawn, which is
  /// the only one a "Seen" line is drawn under. The list is newest-first.
  final String? newestOwnEventId;

  int? indexOf(String eventId) => _byEventId[eventId];
}

class _LoadedIndex {
  _LoadedIndex(this.messages) {
    for (final message in messages) {
      // First wins, matching what a front-to-back search of the list found.
      byEventId.putIfAbsent(message.eventId, () => message);
      (_byRoom[message.roomId] ??= {}).putIfAbsent(
        message.eventId,
        () => message,
      );
    }
  }

  /// The list this was built from; its identity is what keeps the index valid.
  final List<WeftMessage> messages;

  /// Across every leg of a merged conversation.
  final Map<String, WeftMessage> byEventId = {};

  final Map<String, Map<String, WeftMessage>> _byRoom = {};

  /// [eventId] as loaded in [roomId] specifically — a receipt belongs to the
  /// room it was sent in, and a merged chat's other legs do not count.
  WeftMessage? inRoom(String roomId, String eventId) =>
      _byRoom[roomId]?[eventId];
}
