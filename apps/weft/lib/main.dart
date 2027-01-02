import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:clock/clock.dart';
import 'package:background_downloader/background_downloader.dart'
    show FileDownloader;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart' show DeviceMute, DeviceQuiet;
import 'package:weft_share/weft_share.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import 'app/account_keys_setup.dart';
import 'app/ai_settings/program_setting_host.dart';
import 'app/ai_settings/setting_spec.dart';
import 'app/archive_settings.dart';
import 'app/apple_reminders_providers.dart';
import 'app/attention_providers.dart';
import 'app/auto_reply_providers.dart';
import 'app/chat_arrival.dart';
import 'app/companion_providers.dart';
import 'app/first_steps.dart';
import 'app/home_assistant_providers.dart' show integrationsOpenerProvider;
import 'app/home_assistant_todo_providers.dart';
import 'app/sennit_web_providers.dart' show sennitWebPairingPromptProvider;
import 'app/a11y.dart' show showWeftMessage;
import 'app/billing_providers.dart';
import 'app/call_providers.dart' show pushedCallEventsProvider;
import 'app/chat_opener.dart';
import 'app/chat_state_carrier.dart';
import 'app/merge_actions.dart';
import 'app/chat_target.dart';
import 'app/native_calendar_providers.dart';
import 'app/intents.dart';
import 'app/design_strings.dart';
import 'app/error_view.dart';
import 'app/draft_providers.dart';
import 'app/first_start.dart';
import 'app/kept.dart';
import 'app/l10n_labels.dart';
import 'app/localisation.dart';
import 'app/link_hold.dart';
import 'app/long_tasks_background.dart';
import 'app/lost_sign_in_providers.dart';
import 'app/bridge_state_providers.dart';
import 'services/bridges/last_known_states.dart';
import 'app/menus.dart';
import 'app/message_scheduler.dart';
import 'app/notification_providers.dart';
import 'app/on_device_llm_providers.dart';
import 'app/person_memory_providers.dart'
    show memoryHousekeeperProvider, memoryLearnerProvider;
import 'app/providers.dart';
import 'app/reply_reminder_providers.dart';
import 'app/retention_providers.dart';
import 'app/sample_chats.dart';
import 'app/search_providers.dart';
import 'app/session_providers.dart';
import 'app/share_opener.dart';
import 'app/share_providers.dart';
import 'app/shortcuts.dart';
import 'app/snapshot_providers.dart';
import 'app/status_bar.dart';
import 'app/stores.dart';
import 'app/unsent_attachments.dart';
import 'app/update_providers.dart';
import 'app/sync_providers.dart';
import 'app/text_size.dart';
import 'app/labels.dart' show labelSchedulesBookProvider;
import 'app/thread_attention.dart';
import 'app/tip_providers.dart' show tipBiometricsProvider;
import 'app/todo_gamification_providers.dart';
import 'app/todo_providers.dart';
import 'app/transcription_service.dart';
import 'app/counts_opened.dart' show CountsOpened;
import 'app/usage_stats_providers.dart';
import 'app/settings.dart';
import 'features/notifications/quiet_app_screen.dart';
import 'features/settings/debug_log_screen.dart';
import 'features/settings/security_screen.dart';
import 'features/settings/sennit_web_pairing_dialog.dart';
import 'features/settings/sennit_web_screen.dart';
import 'sennit_features.dart';
import 'features/auth/auth_gate.dart';
import 'features/auth/verification_screen.dart';
import 'features/bridges/bridges_screen.dart';
import 'features/bridges/connect_messengers.dart';
import 'features/bridges/network_connection.dart';
import 'features/call/call_overlay.dart';
import 'data/chat_repository.dart';
import 'data/first_sync.dart';
import 'data/once_sender.dart';
import 'data/people_directory.dart';
import 'data/matrix_chat_repository.dart' show MatrixChatRepository;
import 'features/chat/chat_view.dart';
import 'features/companion/companion_chat_screen.dart';
import 'features/chat/media_window.dart';
import 'features/chat/missing_media.dart' show showMediaRecoveryNote;
import 'app/media_recovery.dart' show mediaRecoveryNoteProvider;
import 'app/single_chat.dart';
import 'features/chat/room_link.dart';
import 'features/chat/target_chat_view.dart';
import 'features/inbox/inbox_notes.dart'
    show contactsNoteProvider, designNoteProvider;
import 'features/inbox/inbox_preview.dart';
import 'features/inbox/sample_chats.dart';
import 'features/lock/app_lock.dart'
    show appLockBiometricsProvider, appLockEnabled;
import 'features/lock/lock_screen.dart';
import 'features/lock/screen_shield.dart';
import 'features/merge/merge_screen.dart';
import 'features/notifications/call_apps_screen.dart';
import 'features/notifications/notification_rationale_sheet.dart';
import 'features/notifications/push_explanation_screen.dart';
import 'features/settings/app_lock_screen.dart';
import 'features/settings/backup_screen.dart';
import 'features/settings/models_screen.dart';
import 'features/settings/integrations_screen.dart' show openIntegrations;
import 'features/settings/notifications_screen.dart';
import 'features/settings/pro_screen.dart';
import 'features/settings/sennit_ai_limit_notice.dart';
import 'features/settings/setting_page_opener.dart';
import 'features/settings/surfaces_screen.dart';
import 'features/settings/updates_screen.dart';
import 'features/settings/usage_stats_consent.dart';
import 'features/schedule/scheduled_screen.dart';
import 'features/search/search_screen.dart';
import 'features/share/share_target_sheet.dart';
import 'features/tips/discover_page.dart';
import 'features/tips/tip_actions.dart';
import 'features/tips/tip_card.dart';
import 'features/todo/sample_todo_page.dart';
import 'features/todo/todo_screen.dart' show TodoScreen;
import 'services/todo/home_assistant/home_assistant_todo_sync.dart';
import 'services/web/tab_title.dart';
import 'services/agenda/calendar_mirror_background.dart';
import 'services/agenda/device_calendar.dart' show removeOldEventFiles;
import 'services/analytics/usage_stats.dart';
import 'services/attachments/chat_prefetch.dart';
import 'services/attachments/local_media_storage.dart';
import 'services/attachments/media_windows.dart' show mediaWindowArgument;
import 'services/backup/backup_service.dart' show kSennitVersion;
import 'services/call/pushed_call.dart';
import 'services/diagnostics/debug_log.dart';
import 'services/notifications/background_actions.dart';
import 'services/notifications/background_push.dart';
import 'services/notifications/background_sync.dart';
import 'services/notifications/connection_policy.dart';
import 'services/notifications/conversation_clearer.dart';
import 'services/notifications/kept_replies.dart';
import 'services/notifications/notification_actions.dart';
import 'services/notifications/notification_permission.dart';
import 'services/notifications/push_actions.dart';
import 'services/notifications/push_registration.dart';
import 'services/notifications/unified_push.dart';
import 'services/review/review_prompt.dart' show reviewSessionHadError;
import 'services/schedule/scheduled_actions.dart';
import 'services/siri/siri_messaging.dart';
import 'services/sms/sms_notification_rules.dart';

/// Marks the session as one that went wrong at the first framework or
/// uncaught error, so it never ends in a rating prompt; whatever handled
/// errors before still does.
void _noteErrorsForReview() {
  final flutterHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    reviewSessionHadError = true;
    flutterHandler?.call(details);
  };
  final platformHandler = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    reviewSessionHadError = true;
    return platformHandler?.call(error, stack) ?? false;
  };
}

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // A desktop media window: a second engine that shows one attachment and
  // builds nothing else. First, so a window never pays for the app's start.
  if (args.firstOrNull == mediaWindowArgument) {
    await runMediaWindow(args);
    return;
  }
  // A push woke the process with no user in sight: boot the headless push
  // stack and never build a widget. See `background_push.dart` — this is how
  // notifications work while the app is closed without the app *running*.
  if (args.contains('--unifiedpush-bg')) {
    DebugLog.install(DebugLogRole.push, version: kSennitVersion);
    await runBackgroundPush();
    return;
  }
  // The built-in connection's engine: WeftSyncService starts this whenever
  // the toggle is on and no UI is alive. Same headless stack, kept running.
  if (args.contains('--weft-daemon')) {
    DebugLog.install(DebugLogRole.daemon, version: kSennitVersion);
    await runSyncDaemon();
    return;
  }
  // The periodic job that keeps Sennit's calendar on the phone in step
  // while the app is closed. See `CalendarMirrorWorker`.
  if (args.contains('--calendar-mirror')) {
    DebugLog.install(DebugLogRole.calendar, version: kSennitVersion);
    await runCalendarMirrorBackground();
    return;
  }
  // Downloads going on with the app closed. See `LongTaskEngine`.
  if (args.contains('--long-tasks')) {
    DebugLog.install(DebugLogRole.tasks, version: kSennitVersion);
    await runLongTasksInBackground();
    return;
  }
  // Loads `intl`'s date symbols for every locale before anything can format a
  // timestamp. Awaited rather than fired off: a `DateFormat` built for a locale
  // whose data has not arrived throws, and the first frame of the inbox formats
  // one per row. It is embedded data rather than I/O, so this costs a
  // microtask, not a round trip.
  await initializeDateFormatting();
  // The scrubbed log behind "Send debug log"; it never leaves the phone on
  // its own. See `debug_log.dart`.
  DebugLog.install(DebugLogRole.ui, version: kSennitVersion);
  _noteErrorsForReview();
  // A screen that fails to build says so and offers to try again, instead of
  // Flutter's release-mode grey box filling the window.
  installAppErrorWidget();
  runApp(
    ProviderScope(
      overrides: [
        // Over the screen it was asked from, so Back returns there — the
        // to-do list a source message was opened from.
        chatOpenerProvider.overrideWithValue(
          (context, chatId, {eventId}) => unawaited(
            Navigator.of(context).push(chatRoute(chatId, eventId: eventId)),
          ),
        ),
        mergeStarterProvider.overrideWithValue(openMergeSheet),
        shareOpenerProvider.overrideWithValue(showShareTargetSheet),
        singleChatOpenerProvider.overrideWithValue(openSingleChat),
        integrationsOpenerProvider.overrideWith(
          (ref) =>
              (context) => openIntegrations(context, ref),
        ),
        unlockScreenProvider.overrideWithValue(
          (onDone) => VerificationScreen(onContinue: onDone),
        ),
        // The button of the AI's setting cards that only the user can act on.
        settingPageOpenerProvider.overrideWith(
          (ref) => openSettingPage(
            ref,
            messengers: const BridgesScreen(),
            discover: const DiscoverPage(),
          ),
        ),
        askBridgeProvider.overrideWith(
          (ref) =>
              (network) => ref
                  .read(signedOutNetworksProvider.notifier)
                  .check(network, force: true),
        ),
        firstStartPartsProvider.overrideWithValue(
          FirstStartParts(
            inboxPreview: (design) => InboxPreview(design: design),
            messengers: (onConnected) =>
                ConnectMessengers(onConnected: onConnected),
            callApps: (_) => const CallAppsScreen(),
            notificationSettings: (_) => const NotificationsScreen(),
            explainPush: showPushExplanation,
          ),
        ),
        sampleChatsProvider.overrideWithValue(
          (exits) => SampleChats(
            exits: exits,
            chatView: (target) => TargetChatView(target: target),
            todoPage: (onOpenChat) => SampleTodoPage(onOpenChat: onOpenChat),
          ),
        ),
        afterConnectingPartsProvider.overrideWithValue(
          AfterConnectingParts(
            quietApp: (app) => QuietAppScreen(app: app),
            recoveryKey: (_) => const SecurityScreen(),
            messengers: (_) => const BridgesScreen(),
          ),
        ),
        // What may ask for attention in the chat list, one at a time; see
        // `Attention`.
        attentionPartsProvider.overrideWith(
          (ref) => AttentionParts(
            contactsDue: (ref) => ref.read(contactsNoteProvider),
            designDue: (ref) => ref.read(designNoteProvider),
            askStatistics: (context) => askUsageStatsInChatList(context, ref),
            card: attentionCardFor,
          ),
        ),
        tipPagesProvider.overrideWithValue(
          TipPages(
            mergedChats: (_) => const MergeScreen(),
            widgets: (_) => const SurfacesScreen(),
            appLock: (_) => const AppLockSettingsScreen(),
            models: (_) => const ModelsScreen(),
            pro: (_) => const ProScreen(),
          ),
        ),
        tipBiometricsProvider.overrideWith(
          (ref) => ref.watch(appLockBiometricsProvider).available(),
        ),
        // The browser has no log of its own to send.
        debugLogPageProvider.overrideWithValue(
          kIsWeb ? null : () => const DebugLogScreen(),
        ),
        // The AI companion's conversation, in the parts of a normal chat.
        chatTargetViewProvider.overrideWithValue(
          (target) => TargetChatView(target: target),
        ),
      ],
      child: CountsOpened(
        child: AppRestartScope(builder: (key) => WeftApp(key: key)),
      ),
    ),
  );
}

/// Weft — every conversation, one thread.
class WeftApp extends ConsumerStatefulWidget {
  const WeftApp({super.key});

  @override
  ConsumerState<WeftApp> createState() => _WeftAppState();
}

class _WeftAppState extends ConsumerState<WeftApp> with WidgetsBindingObserver {
  final _navigatorKey = GlobalKey<NavigatorState>();

  /// Counts screens for usage statistics. Each one checks the setting, so
  /// nothing is sent unless the user opted in.
  late final _usageStatsObserver = UsageStatsObserver(
    () => ref.read(usageStatsProvider),
  );
  late final WeftIntents _intents;

  @override
  void initState() {
    super.initState();
    // Read from the provider rather than constructed here: the share sheet
    // stages its files through the same instance, and a second one would take
    // the channel's handler away from this one.
    _intents = ref.read(weftIntentsProvider)
      ..onLink = _handleLink
      ..onShare = _handleShare;
    // The iOS Share Extension's shares arrive through a container rather than an
    // intent, but they arrive at the same place: a share captured while Weft was
    // closed is the same sheet, the same resolver and the same send as one
    // shared into it while it was open.
    ref.read(stagedShareReaderProvider).onShare = _handleShare;
    ref.read(mediaRecoveryNoteProvider).show = () async {
      final context = _navigatorKey.currentContext;
      return context != null &&
          context.mounted &&
          await showMediaRecoveryNote(context);
    };
    // Resume is the one refresh the chat stream cannot provide. A phone that
    // sat in a pocket overnight comes back with a ranking whose recency terms
    // have all decayed, and nothing has to have arrived for the order to be
    // stale — the share sheet is often the *first* thing touched after a
    // resume, from the gallery.
    WidgetsBinding.instance.addObserver(this);
    // After the first frame: a cold-start share must find a navigator to
    // present into, and the initial intent is replayed by the platform side.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _intents.deliverInitialIntent();
    });
    // UnifiedPush handlers must exist before its distributor delivers —
    // including a delivery that cold-started this process. No-op off Android.
    unawaited(ref.read(unifiedPushServiceProvider).initialize());
    // Only this isolate answers requests for the model on the phone; see
    // [OnDeviceLlm].
    ref.read(onDeviceLlmProvider);
    unawaited(_resumeDownloads());
    // New versions for copies no store updates; signed in or not.
    unawaited(ref.read(updateControllerProvider.notifier).start());
  }

  /// A gigabyte of model is the first thing to give back when the system asks.
  @override
  void didHaveMemoryPressure() {
    unawaited(ref.read(onDeviceLlmProvider)?.unload());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _chatArrival.cancel();
    _keptLink.drop();
    _keptShare.drop();
    _backgroundSync?.dispose();
    _inboxSurfaces?.close();
    _snapshotChats?.close();
    _embeddingBackfill?.close();
    _homeAssistantTodos?.close();
    _uploadingRepository?.close();
    _unsentAttachments.stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _backgroundSync?.appInFront(
      inFront:
          state == AppLifecycleState.resumed ||
          state == AppLifecycleState.inactive,
    );
    // The notice above the chats is out of sight now, and may never have been
    // in it.
    if (state == AppLifecycleState.hidden) {
      unawaited(ref.read(lostSignInsProvider)?.tell());
    }
    // The process may not get another chance once it is in the background.
    if (state == AppLifecycleState.paused) {
      unawaited(DebugLog.current?.flush());
      // Its connection would only be cut off. A desktop keeps it.
      if (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android) {
        unawaited(ref.read(homeAssistantTodoSyncProvider)?.paused());
      }
    }
    if (state != AppLifecycleState.resumed) return;
    _refreshInboxSurfaces();
    unawaited(_pushActions?.run());
    // Signed back in elsewhere while away: the notice and the notification go.
    unawaited(_recheckLostSignIns());
    // The resume that matters most: the Share Extension runs while Weft is
    // backgrounded, so the share is already staged by the time the user comes
    // back to it — often by tapping Weft immediately afterwards.
    unawaited(_drainStagedShares());
    // Messages deleted while away, still showing in the shade.
    unawaited(_sweepRedacted?.call());
    // Sennit AI given to the account, or bought elsewhere, shows up without
    // a relaunch. Throttled inside.
    unawaited(ref.read(proControllerProvider.notifier).checkAccountIfDue());
    // Answers and moves made while away, into Sennit's calendar on the phone.
    unawaited(_syncCalendarMirror());
    // Event files handed to a calendar app an hour or more ago.
    unawaited(removeOldEventFiles());
    // To-dos ticked in Apple Reminders while away.
    ref.read(reminderSyncProvider)?.resumed();
    // And in the Home Assistant list.
    ref.read(homeAssistantTodoSyncProvider)?.resumed();
    // A pusher the homeserver dropped while away, registered again.
    _recheckPusherIfDue();
    // The AI companion's next message, prepared or delivered. A no-op until
    // the user turns it on.
    unawaited(ref.read(companionServiceProvider).plan());
  }

  /// When this device's pusher was last checked against the homeserver;
  /// null until the first registration after sign-in has run.
  DateTime? _pusherCheckedAt;

  /// Runs the registration again, which lists the account's pushers and
  /// writes this device's back only when it is missing or different.
  void _recheckPusherIfDue() {
    final now = DateTime.now();
    if (!pusherRecheckDue(_pusherCheckedAt, now)) return;
    _pusherCheckedAt = now;
    // Refreshed, not only invalidated: on iOS nothing listens to it outside
    // the settings screen, so an invalidation alone would never rerun it.
    ref.refresh(pushRegistrationProvider.future).ignore();
  }

  Future<void> _syncCalendarMirror() async {
    try {
      await ref.read(calendarMirrorProvider)?.sync();
    } on Object catch (error) {
      debugPrint('weft: Sennit calendar sync: $error');
    }
  }

  /// The inbox subscription that keeps every out-of-app surface current.
  ///
  /// One subscription for both of them — the launcher's share targets and the
  /// companion-surface snapshot — because they are the same signal read two
  /// ways, and a second `listenManual` on [chatsProvider] would be a second
  /// listener on one stream with no second question to ask it.
  ///
  /// Held rather than declared with `ref.listen` in [build] for one reason:
  /// `ref.listen` subscribes on the first frame, and subscribing to
  /// [chatsProvider] builds the repository — which reads the stores and the
  /// session. Neither exists before the auth gate has passed, so the
  /// subscription starts when the session becomes ready and is closed when it
  /// stops being.
  ProviderSubscription<AsyncValue<List<Chat>>>? _inboxSurfaces;

  /// Follows the unread counts the widget and the watch show: the inbox
  /// without the threads the user turned notifications off for. Its own
  /// subscription, since a mute that starts or ends moves them with no change
  /// to the inbox.
  ProviderSubscription<List<Chat>?>? _snapshotChats;

  /// Keeps the search backfill running for as long as there is a session.
  ProviderSubscription<EmbeddingBackfill?>? _embeddingBackfill;

  /// Hands each new access token to the iOS notification service extension,
  /// for as long as there is a session. See [_startNotificationShare].
  StreamSubscription<String?>? _notificationShareTokens;

  /// Keeps device sync running — and rebuilt when it is switched on or off —
  /// for as long as a session is ready. Held for the same reason as
  /// [_embeddingBackfill].
  ProviderSubscription<DeviceSyncRunner?>? _deviceSync;
  ProviderSubscription<HomeAssistantTodoSync?>? _homeAssistantTodos;

  /// Attachments that did not go out by themselves, said wherever the user is.
  ProviderSubscription<ChatRepository>? _uploadingRepository;
  late final _unsentAttachments = UnsentAttachmentNotices(
    () => _navigatorKey.currentContext,
  );

  /// Clears a conversation the user read somewhere else.
  ///
  /// Held here rather than in a provider because it is *stateful in the way
  /// that matters*: what it remembers is which chats were unread on the last
  /// tick, and a rebuilt instance would have an empty set and clear nothing on
  /// the tick after — which is exactly the tick a laptop's receipt lands on.
  late final ReadElsewhereWatcher _readElsewhere = ReadElsewhereWatcher(
    ConversationClearer(
      // `dismissRead` rather than the shared dismisser: a chat answered from
      // its notification becomes read too, and its row is showing the answer.
      dismissChat: (chatId) async => _dismissRead?.call(chatId),
      republish: ref.read(conversationClearerProvider).republish,
    ),
  );

  /// `WeftNotificationService.dismissRead`, once the service is up.
  NotificationDismisser? _dismissRead;

  /// [WeftNotificationService.sweepRedacted], once notifications are up.
  Future<void> Function()? _sweepRedacted;

  /// Follows the inbox for as long as there is one.
  ///
  /// Every tick, and deliberately: [ShareShortcutService] and [SnapshotWriter]
  /// each decide whether a tick is worth a platform call, and both say no to
  /// nearly all of them. Idempotent, because the session state stream re-emits
  /// `ready` on every reconnection.
  ///
  /// The gate is pushed at the writer before the first list arrives, because
  /// `ref.listen` below only fires on *changes*: without this, a launch into an
  /// app where widgets are already switched on would write the switched-off
  /// payload until the user next touched the setting.
  ///
  /// [WatchReplyHandler.start] is called here rather than lazily on the first
  /// reply, and that ordering is load-bearing in the one case that matters: a
  /// watch reply can be what *starts* this process, and a handler installed
  /// after the platform had already tried to deliver would lose it. Starting at
  /// session-ready means the queue exists before the inbox does, which is
  /// exactly the state it was built to sit in.
  void _startInboxSurfaces() {
    unawaited(
      ref
          .read(snapshotWriterProvider)
          .applySettings(ref.read(snapshotSettingsProvider)),
    );
    ref.read(watchReplyHandlerProvider).start();
    // What is kept about a chat follows it into a merge and out again, on
    // whichever device that was made.
    ref.read(chatStateCarrierProvider);
    _startNotificationShare();
    _startPushActions();
    _startBridgeStates();
    // Every feature's own start, the AI companion's next message among them.
    final features = ref.read(featureRegistryProvider);
    unawaited(features.onSignedIn(featureContext(ref.read)));
    _inboxSurfaces ??= ref.listenManual(chatsProvider, (_, next) {
      final chats = next.value;
      if (chats == null) return;
      _roomsHere = switch (ref.read(chatRepositoryProvider)) {
        final FirstSyncState state => !state.receivingFirstSync,
        _ => true,
      };
      unawaited(ref.read(shareShortcutServiceProvider).refresh(chats));
      // And for the iOS notification service extension: the room directory
      // it titles notifications from, and the room keys it decrypts with.
      _refreshNotificationShare(chats);
      // The same list, read a third way: the writer decides what a watch may
      // see, and this decides whether a reply from one names a conversation
      // that still exists. Cheap on every tick — with an empty queue it assigns
      // a field and returns.
      unawaited(ref.read(watchReplyHandlerProvider).refresh(chats));
      // And a fourth: a chat that has stopped being unread with nothing on
      // *this* device having read it was read on another one. The clearing
      // push covers a phone that is asleep; this covers one that is awake and
      // holding a socket open, which the gateway may skip entirely.
      unawaited(_readElsewhere.onChats(chats));
      // And every feature that follows the chat list: reply reminders queue
      // and take back reminders, greetings find today's birthdays.
      features.onChats(featureContext(ref.read), chats);
      // A launch drain almost always arrives before the first chat list does,
      // and a share sheet with no conversations in it is not worth spending a
      // staged share on. This is where the inbox finally exists.
      if (_drainPending) unawaited(_drainStagedShares());
      // And the same moment for a share or a link that arrived through an
      // intent. Opened from inside this subscription rather than from a `ref.listen` in `build`, which would subscribe to
      // `chatsProvider` on the first frame and so build the repository — and
      // with it the session — above the auth gate, before either exists.
      _openKept();
      _chatArrival.onChats();
      // A button on a push that waited for a connection, or for its chat.
      unawaited(_pushActions?.retry());
    }, fireImmediately: true);
    _snapshotChats ??= ref.listenManual(attentionChatsProvider, (_, chats) {
      if (chats == null) return;
      unawaited(ref.read(snapshotWriterProvider).refresh(chats));
    }, fireImmediately: true);
    unawaited(_drainStagedShares());
  }

  /// Stops following the inbox and takes back everything left outside the app.
  ///
  /// The subscription is closed *first*: a chat list emitted between the
  /// removal and the unsubscribe would republish everything that was just
  /// removed, which is the one ordering that leaks.
  ///
  /// The snapshot is *deleted* rather than rewritten empty. A blank payload
  /// says "switched off in Settings" and would leave a widget pointing at a
  /// setting; an absent one says "nobody is signed in", which is what has
  /// actually happened and what the surfaces render a sign-in prompt for.
  ///
  /// A reply still queued at this point is *failed back* rather than kept. It
  /// was dictated against a session that has gone away, the watch is still
  /// showing it as sending, and the next session is a different account — so
  /// there is no later moment at which sending it would be right.
  void _stopInboxSurfaces() {
    unawaited(_bridgeStates?.cancel());
    _bridgeStates = null;
    _pusherCheckedAt = null;
    _inboxSurfaces?.close();
    _inboxSurfaces = null;
    _roomsHere = false;
    _snapshotChats?.close();
    _snapshotChats = null;
    unawaited(_notificationShareTokens?.cancel());
    _notificationShareTokens = null;
    final share = ref.read(notificationShareWriterProvider);
    if (share != null) unawaited(share.clear());
    unawaited(ref.read(smsNotificationRulesProvider)?.clear());
    unawaited(ref.read(shareShortcutServiceProvider).clear());
    unawaited(ref.read(snapshotWriterProvider).clear());
    unawaited(ref.read(watchReplyHandlerProvider).clear());
    unawaited(
      ref.read(featureRegistryProvider).onSignedOut(featureContext(ref.read)),
    );
  }

  /// The buttons on a push, iOS only: see [PushActionRunner].
  PushActionRunner? _pushActions;

  void _startPushActions() {
    if (!NotificationPlatform.isIOS || _pushActions != null) return;
    ChatRepository repository() => ref.read(chatRepositoryProvider);
    final runner = _pushActions = PushActionRunner(
      gateway: const PushActionChannel(),
      chatForRoom: (roomId) => repository().chatForRoom(roomId),
      caughtUp: () async {
        if (kDemoMode) return true;
        try {
          await ref
              .read(matrixSessionProvider)
              .client
              .firstSyncReceived
              ?.timeout(const Duration(seconds: 8));
          return true;
        } on Object {
          return false;
        }
      },
      sendOnce: (chatId, text, {required id}) async {
        final to = repository();
        if (to case final OnceSender once) {
          return once.sendOnce(chatId, text, id: id);
        }
        await to.send(chatId, text);
        return true;
      },
      markReadUpTo: (roomId, eventId) async {
        if (repository() case final OnceSender once) {
          await once.markReadUpTo(roomId, eventId);
        }
      },
      markRead: (chatId) => repository().markRead(chatId),
      mute: (chatId, until) => ref
          .read(notificationPolicyProvider.notifier)
          .muteChat(chatId, until: until),
      remind: (chat, at) => ref
          .read(reminderListProvider.notifier)
          .add(chatReminder(chatId: chat.id, chatTitle: chat.title, at: at)),
      keepUnsent: (action, chat) {
        final outbox = ref.read(messageSchedulerProvider.notifier)
          ..schedule(
            ScheduledMessage.to(
              (chat == null ? null : OutgoingPerson.of(chat)) ??
                  OutgoingPerson(
                    chatId: action.roomId,
                    roomId: action.roomId,
                    network: '',
                    name: '',
                  ),
              id: action.id,
              body: action.text.trim(),
              dueAt: clock.now(),
            ),
          );
        unawaited(outbox.tick());
      },
    );
    unawaited(runner.run());
  }

  /// Gives the iOS notification service extension the account, now and on
  /// every new token, so a push that arrives while Sennit is closed can be
  /// fetched, decrypted and shown with the sender and their picture.
  ///
  /// Only once the session is ready, like the other surfaces: before that
  /// there is no token, and after sign-out [_stopInboxSurfaces] takes it back.
  void _startNotificationShare() {
    final share = ref.read(notificationShareWriterProvider);
    if (share == null) return;
    final session = ref.read(matrixSessionProvider);
    Future<void> write() async {
      if (!session.isInitialized) return;
      final client = session.client;
      final homeserver = client.homeserver;
      final userId = client.userID;
      final token = client.accessToken;
      if (homeserver == null || userId == null || token == null) return;
      await share.setSession(
        homeserver: homeserver.toString(),
        userId: userId,
        accessToken: token,
      );
      _refreshNotificationShare();
    }

    unawaited(write());
    _notificationShareTokens ??= session.accessTokens.listen(
      (_) => unawaited(write()),
    );
  }

  /// The inbox, the preview setting and the words, to the extension. The
  /// writer skips what has not changed.
  void _refreshNotificationShare([List<Chat>? chats]) {
    if (_inboxSurfaces == null && chats == null) return;
    final share = ref.read(notificationShareWriterProvider);
    final list = chats ?? ref.read(chatsProvider).value;
    if (list != null) _refreshSmsNotificationRules(list);
    if (share == null || list == null) return;
    final policy = ref.read(notificationPolicyProvider);
    final labels = ref.read(labelSchedulesBookProvider);
    final now = clock.now();
    final sounds = ref.read(notificationSoundLibraryProvider).value;
    final bridgeBots = bridgeBotsOf(ref.read(matrixSessionProvider).client);
    unawaited(
      share.refresh(
        chats: list,
        showPreviews: policy.showPreviews,
        // Photos in notifications, never while the app lock is on.
        showImages: !appLockEnabled(ref.read(storesProvider).settings),
        quietArchived: ref.read(keepArchivedProvider),
        words: weftNotifyStringsFrom(weftPlatformL10n()),
        // Only a file that is there: a missing one plays the default.
        soundFor: (chatId) => sounds?.resolve(policy.soundFor(chatId))?.name,
        muteFor: (chat, source) => DeviceMute.of(
          chatId: chat.id,
          network: source.network,
          policy: policy,
          now: now,
          labels: labels,
        ),
        quiet: DeviceQuiet.of(policy),
        bypassesQuiet: (chatId) => policy.overrideFor(chatId).bypassQuietHours,
        ownNames: () => MatrixNotificationSession.forClient(
          ref.read(matrixSessionProvider).client,
        ).ownDisplayNames,
        bots: shareBots(
          bridgeBots.bots,
          losses: ref.read(lostSignInsProvider),
          policy: policy,
        ),
        botRooms: bridgeBots.rooms,
        people: ref.read(chatRepositoryProvider).peopleOrNone,
      ),
    );
  }

  /// The notification settings for texts, which Android's receiver and
  /// `SmsChannel.swift` show without Dart running. The writer skips what has
  /// not changed.
  void _refreshSmsNotificationRules(List<Chat> chats) {
    final writer = ref.read(smsNotificationRulesProvider);
    if (writer == null) return;
    final policy = ref.read(notificationPolicyProvider);
    final sounds = ref.read(notificationSoundLibraryProvider).value;
    unawaited(
      writer.refresh(
        smsNotificationRules(
          chats: chats,
          policy: policy,
          now: clock.now(),
          labels: ref.read(labelSchedulesBookProvider),
          quietArchived: ref.read(keepArchivedProvider),
          contactNames: ref
              .read(storesProvider)
              .settings
              .getBool(WeftSettings.useDeviceContactNames),
          soundFor: (chatId) => sounds?.resolve(policy.soundFor(chatId)),
          hiddenPreview: NotificationPlatform.isIOS
              ? weftPlatformL10n().notificationHiddenPreview
              : null,
          ownNames: () => MatrixNotificationSession.forClient(
            ref.read(matrixSessionProvider).client,
          ).ownDisplayNames,
        ),
      ),
    );
  }

  /// Re-ranks the share targets and rewrites the snapshot.
  ///
  /// Cheap to call on any signal: both services compare what they would publish
  /// against what they last published and do nothing at all when they match,
  /// which is the common case.
  void _refreshInboxSurfaces() {
    if (_inboxSurfaces == null) return;
    final chats = ref.read(chatsProvider).value;
    if (chats == null) return;
    unawaited(ref.read(shareShortcutServiceProvider).refresh(chats));
    unawaited(
      ref
          .read(snapshotWriterProvider)
          .refresh(ref.read(attentionChatsProvider) ?? chats),
    );
    unawaited(ref.read(watchReplyHandlerProvider).refresh(chats));
  }

  /// A drain was asked for before there was anywhere to put its result.
  ///
  /// Shares wait in the container until each can have its sheet: kept in
  /// memory instead, only the newest would be left.
  bool _drainPending = false;

  /// Reads whatever the iOS Share Extension staged while Sennit was not running.
  ///
  /// Cheap on every other platform and on an empty container alike: one channel
  /// call that answers with an empty list, or a [MissingPluginException] that
  /// [WeftStagedShares] reads as the same thing. Never throws.
  Future<void> _drainStagedShares() async {
    // Signed out they are read at once, so that they are kept, and said to be,
    // like a share from an intent.
    final signedOut = switch (ref.read(sessionStateProvider).value) {
      WeftSessionState.loggedOut || WeftSessionState.softLoggedOut => true,
      _ => false,
    };
    if (!signedOut && !_canOpen) {
      _drainPending = true;
      return;
    }
    _drainPending = false;
    await ref.read(stagedShareReaderProvider).drain(owner: () => _owner);
  }

  /// Whether the notification service has been started for this session.
  ///
  /// Guarded rather than keyed off the provider alone because the session state
  /// stream re-emits `ready` on reconnections, and starting twice would install
  /// a second subscription on the pipeline — two notifications per message.
  bool _notificationsStarted = false;

  /// Pauses this engine's sync loop in the background while a push gateway
  /// covers delivery; Android only, where the process outlives the screen.
  BackgroundSyncGate? _backgroundSync;

  static const _syncControl = MethodChannel('com.bostrot.weft/sync_control');

  /// Whether a registered gateway, and not this engine, is what delivers
  /// while Sennit is in the background.
  Future<bool> _pushCoversBackground() async {
    final registration = await ref.read(pushRegistrationProvider.future);
    if (!registration.isRegistered) return false;
    // The built-in connection is this engine until the task is swiped away.
    final status = await _syncControl.invokeMethod<Map<Object?, Object?>>(
      'status',
    );
    return status?['enabled'] != true;
  }

  /// Turns the built-in connection off where a pusher now delivers, and
  /// offers it back where push has stopped; see [settleConnection].
  Future<void> _settleConnection(PushRegistrationStatus status) async {
    bool? connectionOn;
    try {
      final state = await _syncControl.invokeMethod<Map<Object?, Object?>>(
        'status',
      );
      connectionOn = state?['enabled'] == true;
    } on Object {
      return;
    }
    final step = settleConnection(
      settings: ref.read(storesProvider).settings,
      status: status,
      connectionOn: connectionOn,
    );
    switch (step) {
      case ConnectionStep.none:
        return;
      case ConnectionStep.turnOff:
        await _syncControl
            .invokeMethod<void>('setEnabled', {'enabled': false})
            .catchError((Object e) {});
      case ConnectionStep.offer:
        await _offerConnection();
    }
  }

  /// Push stopped working where it had replaced the built-in connection.
  Future<void> _offerConnection() async {
    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    final wanted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.connectionOfferTitle),
        content: Text(context.l10n.connectionOfferBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonNotNow),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.connectionOfferAction),
          ),
        ],
      ),
    );
    if (wanted != true) return;
    try {
      await _syncControl.invokeMethod<void>('setEnabled', {'enabled': true});
      await _syncControl.invokeMethod<void>('requestBatteryExemption');
    } on Object catch (error) {
      debugPrint('weft: could not turn the connection on: $error');
    }
  }

  /// Starts notifications once, after sign-in.
  ///
  /// After sign-in and not at launch, because everything below it needs a
  /// client: the pipeline fetches and decrypts events through the session, and
  /// the pusher is registered against the account. A logged-out Sennit has
  /// nothing to be notified about.
  Future<void> _startNotifications() async {
    if (_notificationsStarted) return;
    _notificationsStarted = true;

    _listenForVerificationRequests();

    final service = await ref.read(notificationServiceProvider.future);
    if (service == null || !mounted) {
      return;
    }

    // One router. A notification tap produces the same `weft://chat/<id>` a
    // shared link does, goes through the same `WeftLink.parse`, and lands in
    // the same `_handleLink` — so tapping a merged contact's notification opens
    // the merged conversation rather than one source room.
    service.onOpenLink = (url) {
      final link = WeftLink.parse(url);
      if (link != null) _handleLink(link);
    };

    // Reply, mark read and mute for an hour. Built here rather than in a
    // provider because it needs `service.dismissChat`, and a provider that
    // reached back into the one being built would be a cycle. It holds no
    // state, so constructing it alongside the service costs nothing.
    final keptReplies = KeptReplies(ref.read(storesProvider).settings);
    final actions = NotificationActionHandler(
      repository: ref.read(chatRepositoryProvider),
      muteChat: ref.read(notificationPolicyProvider.notifier).muteChat,
      dismiss: service.dismissChat,
      // Android redraws the conversation with the answer; see the handler.
      showReply: NotificationPlatform.isAndroid ? service.showOwnReply : null,
      stopReplyReminder: ref.read(replyReminderServiceProvider).dismiss,
      neverRemindChat: (chatId) async => ref
          .read(replyReminderSettingsProvider.notifier)
          .setChatExcluded(chatId, excluded: true),
      remindLater: (chatId, {required roomId, required at}) {
        final chats = ref.read(chatsProvider).value ?? const <Chat>[];
        final chat =
            chats.where((c) => c.id == chatId).firstOrNull ??
            ref.read(chatRepositoryProvider).chatForRoom(roomId);
        return ref
            .read(reminderListProvider.notifier)
            .add(
              chatReminder(
                chatId: chatId,
                chatTitle: chat?.title ?? '',
                at: at,
              ),
            );
      },
      notSent: (reply) => tellReplyNotSent(reply, keptReplies),
      kept: keptReplies,
    );
    // Those a process left behind that Android ended.
    if (ref.read(chatRepositoryProvider) case final MatrixChatRepository chats
        when NotificationPlatform.isAndroid) {
      unawaited(
        settleKeptReplies(keptReplies, chats).then(
          (_) => mounted ? ref.read(draftsProvider.notifier).reload() : null,
        ),
      );
    }
    service.onAction = (activation) => unawaited(actions.handle(activation));
    // Reply and mark read from the car, a watch or the lock screen arrive in
    // the plugin's own isolate. While this one is alive they are done here,
    // on this client, rather than on a second one opened beside it.
    NotificationActionServer.serve(actions.handle);
    // And pokes from Sennit's gateway that FCM delivers to its own isolate
    // while this one is in the background. A call they name rings here, on
    // Android: the paused sync loop would bring it only once Sennit is open.
    final waitingPushes = ref.read(waitingPushesProvider);
    servePushes(
      (data) => handlePushAndRing(
        data,
        handle: (push) async {
          await service.handlePush(push);
          await waitingPushes.settle(service.handlePush);
        },
        load: NotificationPlatform.isAndroid
            ? (roomId, eventId) async => ref
                  .read(matrixSessionProvider)
                  .client
                  .getRoomById(roomId)
                  ?.getEventById(eventId)
            : null,
        ring: ref.read(pushedCallEventsProvider).add,
      ),
    );
    if (NotificationPlatform.isAndroid) {
      WeftMatrixSession session() => ref.read(matrixSessionProvider);
      final gate = _backgroundSync = BackgroundSyncGate(
        setSyncing: ({required enabled}) =>
            session().client.backgroundSync = enabled,
        // A zero timeout: answer now, not after the 30-second long-poll.
        catchUp: () => session().client.oneShotSync(timeout: Duration.zero),
        pushCovers: _pushCoversBackground,
      );
      service.beforePush = gate.beforePush;
    }
    // Siri: "Read my messages", dictated replies, "mark as read".
    // iOS delivers these intents only once the user has allowed Siri for
    // Sennit, which is asked for in the notification settings.
    final siri = NotificationPlatform.isIOS
        ? SiriMessaging(
            repository: ref.read(chatRepositoryProvider),
            chats: () => ref.read(attentionChatsProvider) ?? const [],
            policy: () => ref.read(notificationPolicyProvider),
            words: () => weftNotifyStringsFrom(weftPlatformL10n()),
          )
        : null;
    if (siri != null) unawaited(siri.start());
    // Opening a conversation has to clear its row in the shade, and the screen
    // that shows the messages cannot reach the service without building the
    // whole notification stack. Handing it the one function it needs keeps
    // that dependency one-way.
    ref.read(notificationDismisserProvider.notifier).use(service.dismissChat);
    _dismissRead = service.dismissRead;
    _sweepRedacted = service.sweepRedacted;

    await service.start();
    // Pushes that came while the message index did not open.
    unawaited(waitingPushes.settle(service.handlePush));
    // Messages deleted while Sennit was closed, whose notifications the iOS
    // service extension posted; again on every return to the app.
    unawaited(service.sweepRedacted());

    // Started alongside notifications rather than in a step of its own,
    // because they subscribe to the same stream for the same reason: a message
    // has arrived and something has to decide about it. The guard above covers
    // both — a second subscription would answer every message twice, which for
    // this one means sending two messages.
    ref.read(autoReplyServiceProvider)?.start();
    // Same stream, same reason; it reads nothing until the user switches the
    // assistant on in the to-do list's settings.
    ref.read(todoAgentProvider)?.start();
    // Keeps the to-do score in the direct chats current; writes nothing
    // until the user shares their points.
    ref.read(todoScorePublisherProvider)?.start();
    // Same stream again: a voice message is transcribed as it arrives when
    // the user switched that on, whether or not its chat is open.
    ref.read(transcriptionOnArrivalProvider)?.start();

    // Not over the steps after sign-in: a rationale sheet that slid up over
    // the verification screen made it look skipped. The steps include the
    // notification question on a first start, which settles this one.
    await untilSignInStepsDone(ref);
    if (!mounted) return;
    await _ensureNotificationPermission();
    // Registration and rule reconciliation both need permission to have been
    // settled first: on iOS the APNs token does not exist until the user has
    // said yes, so registering before the prompt reliably yields `noToken`.
    await _explainPushOnce();
    final registration = await ref.read(pushRegistrationProvider.future);
    _pusherCheckedAt = DateTime.now();
    if (NotificationPlatform.isAndroid) {
      await _settleConnection(registration.status);
      // A retry from the settings screen, or a token that arrives late, is a
      // new answer to the same question.
      ref.listenManual(pushRegistrationProvider, (_, next) {
        final status = next.value?.status;
        if (status != null) unawaited(_settleConnection(status));
      });
    }
    await reconcilePushRules(
      session: ref.read(matrixSessionProvider),
      policy: ref.read(notificationPolicyProvider),
      chats: ref.read(chatsProvider).value ?? const [],
    );
  }

  /// Whether a verification screen for an incoming request is already up,
  /// so a re-sent request does not stack a second one.
  bool _verificationShowing = false;

  /// Answers "verify this session?" started from the user's *other* device.
  ///
  /// Element on the laptop (or any client) sends a to-device verification
  /// request; without this listener it expired silently and Sennit looked
  /// unable to verify. The push lands in the same screen the devices list
  /// and the login flow use — one verification path, three doors.
  void _listenForVerificationRequests() {
    final session = ref.read(matrixSessionProvider);
    if (!session.isInitialized) return;
    session.client.onKeyVerificationRequest.stream.listen((request) {
      if (!mounted || _verificationShowing) return;
      final navigator = _navigatorKey.currentState;
      if (navigator == null) return;
      _verificationShowing = true;
      unawaited(
        navigator
            .push(
              MaterialPageRoute<void>(
                builder: (context) => VerificationScreen(
                  incoming: request,
                  onContinue: () => Navigator.of(context).pop(),
                ),
              ),
            )
            .whenComplete(() => _verificationShowing = false),
      );
    });
  }

  /// Shows the rationale sheet, then spends the one OS prompt.
  ///
  /// Only once ever: [WeftSettings.notifyPermissionAsked] records that the
  /// prompt has been spent, because a second `requestPermission` returns the
  /// first answer without showing anything, and a sheet that leads to no dialog
  /// is a sheet that lies.
  Future<void> _ensureNotificationPermission() async {
    if (!NotificationPlatform.needsPermissionPrompt) return;
    final settings = ref.read(storesProvider).settings;
    if (notificationPermissionAsked(settings)) return;

    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) return;

    final wanted = await showNotificationRationale(context);
    if (!wanted || !mounted) return;

    markNotificationPermissionAsked(settings);
    final service = await ref.read(notificationServiceProvider.future);
    await service?.requestPermission();
  }

  /// Explains Sennit's push gateway, once, before a store build registers
  /// with it; nothing reaches the gateway until the user has answered.
  Future<void> _explainPushOnce() async {
    if (!NotificationPlatform.supportsPush) return;
    if (migrateRetiredPushGateway(ref.read(storesProvider).settings)) {
      ref.read(settingsRevisionProvider.notifier).bump();
    }
    if (ref.read(pushModeProvider) != null) return;
    if (await ref.read(pushTransportProvider.future) == null) return;
    // Nothing to wake the device for; the notification settings explain it
    // when they are allowed there.
    if (await notificationsAllowed() == false) return;

    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    final useSennit = await showPushExplanation(context);
    if (useSennit == null || !mounted) return;

    final mode = useSennit ? PushGatewayMode.sennit : PushGatewayMode.off;
    final settings = ref.read(storesProvider).settings;
    settings.setString(WeftSettings.notifyPushMode, mode.name);
    ref.read(settingsRevisionProvider.notifier).bump();
    // "Another way" lands where the other ways are.
    final navigator = _navigatorKey.currentState;
    if (!useSennit && navigator != null) {
      final route = MaterialPageRoute<void>(
        builder: (_) => const NotificationsScreen(),
      );
      unawaited(navigator.push(route));
    }
  }

  /// The page of a long task, unless it is the one on screen: a backup shows
  /// its progress there, and a second page would not.
  void _openTaskPage(NavigatorState navigator, LongTaskPage page) {
    final name = 'task/${page.name}';
    Route<dynamic>? top;
    navigator.popUntil((route) {
      top ??= route;
      return true;
    });
    if (top?.settings.name == name || (top is DialogRoute<dynamic>)) return;
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          settings: RouteSettings(name: name),
          builder: (_) => switch (page) {
            LongTaskPage.models => const ModelsScreen(),
            LongTaskPage.backup => const BackupScreen(),
            LongTaskPage.web => const SennitWebScreen(),
          },
        ),
      ),
    );
  }

  /// Downloads that were begun and not finished go on, whatever ended them.
  Future<void> _resumeDownloads() async {
    try {
      final installer = ref.read(modelInstallerProvider);
      if (NotificationPlatform.isAndroid || NotificationPlatform.isIOS) {
        await installer.adoptOlder(FileDownloader());
      }
      await installer.resumeWanted();
    } on Object catch (error) {
      debugPrint('weft: downloads not resumed: ${error.runtimeType}');
    }
  }

  void _handleLink(WeftLink link) {
    final navigator = _navigatorKey.currentState;
    if (navigator == null) return;
    // Whatever is opened now is what the user wants to see.
    _chatArrival.cancel();
    if (_linkHold.holds(link)) return;

    if (_needsAccount(link)) {
      if (!_canOpen) {
        _selectedAtKeep = ref.read(selectedChatProvider);
        _keep(_keptLink, link);
        return;
      }
      _keptLink.drop();
    }

    switch (link) {
      case OpenPushedChatLink(:final roomId):
        if (ref.read(chatsProvider).value == null) {
          _keep(_keptLink, link);
          return;
        }
        if (ref.read(chatRepositoryProvider).chatForRoom(roomId) == null) {
          navigator.popUntil((route) => route.isFirst);
          _selectedAtTap = ref.read(selectedChatProvider);
        }
        _chatArrival.open(roomId);
      case OpenChatLink(:final chatId, :final eventId):
        // A tap on a text's notification can be what started the app. The
        // conversation screen reads the repository in its first frame, and
        // before the session is up there is none: a blank screen for good.
        if (ref.read(chatsProvider).value == null) {
          _keep(_keptLink, link);
          return;
        }
        _openChat(navigator, chatId, eventId: eventId);
      case OpenSearchLink(:final query):
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => SearchScreen(initialQuery: query),
          ),
        );
      case OpenRoomLink():
        _openRoom(navigator, link);
      case OpenUserLink():
        // DM creation from a user link needs the start-chat flow; until then
        // the inbox is the honest landing place.
        debugPrint('weft: user link — start-chat flow pending');
      case ComposeSmsLink():
        unawaited(_composeSms(navigator, link));
      case ComposeMessageLink():
        _compose(navigator, link);
      case OpenSignInLink():
        unawaited(_openSignIn(navigator, link));
      case OpenInboxLink():
        navigator.popUntil((route) => route.isFirst);
      case OpenUpdatesLink():
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const UpdatesScreen()),
        );
      case OpenTaskLink(:final page):
        _openTaskPage(navigator, page);
      case OpenCompanionLink():
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const CompanionChatScreen()),
        );
      case OpenScheduledLink():
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const ScheduledScreen()),
        );
      case OpenTodoLink(:final todoId):
        final todo = ref
            .read(todoListProvider)
            .where((item) => item.id == todoId)
            .firstOrNull;
        final source = todo?.latestSource;
        if (source?.roomId ?? todo?.chatId case final chatId?) {
          _openChat(navigator, chatId, eventId: source?.eventId);
        } else {
          navigator.push(
            MaterialPageRoute<void>(builder: (_) => const TodoScreen()),
          );
        }
    }
  }

  /// A matrix.to or `matrix:` room link from outside the app: opens the
  /// room, or asks before joining one the user is not in.
  void _openRoom(NavigatorState navigator, OpenRoomLink link) {
    unawaited(
      openRoomLink(
        navigator.context,
        repository: ref.read(chatRepositoryProvider),
        link: link,
        open: (chatId) => _openChat(navigator, chatId, eventId: link.eventId),
      ),
    );
  }

  /// A link and a share to be opened once there is an inbox to open them in.
  final _keptLink = Kept<WeftLink>();
  final _keptShare = Kept<SharedPayload>(
    onDrop: (share) => unawaited(share.discard()),
  );

  /// Nobody is signed in, or somebody is only just signing in.
  bool _nobodyHere = false;

  /// The chat list came since the first sync was through. The sync is through
  /// a moment before the list has its rooms, and until then every room looks
  /// like one the user is not in.
  bool _roomsHere = false;

  /// Whether what comes from outside can be opened: somebody is signed in,
  /// past the steps after a sign-in, and their rooms are here.
  ///
  /// Not asked of the chat list alone: signed out, that is an empty list and
  /// not a missing one.
  bool get _canOpen =>
      ref.read(sessionSignedInProvider) &&
      ref.read(signInStepsDoneProvider) &&
      _roomsHere;

  static bool _needsAccount(WeftLink link) => switch (link) {
    OpenRoomLink() ||
    OpenChatLink() ||
    OpenPushedChatLink() ||
    OpenTodoLink() ||
    OpenSearchLink() ||
    OpenCompanionLink() ||
    OpenScheduledLink() ||
    ComposeSmsLink() ||
    ComposeMessageLink() ||
    OpenTaskLink() ||
    OpenSignInLink() => true,
    OpenInboxLink() || OpenUpdatesLink() || OpenUserLink() => false,
  };

  /// The account signed in to, where there is one.
  String? get _account {
    if (kNoMatrix) return null;
    final session = ref.read(matrixSessionProvider);
    return session.isInitialized ? session.client.userID : null;
  }

  /// Whose Sennit this is: the account signed in, or the one whose session the
  /// server ended. Null while it is nobody's.
  String? get _owner {
    if (kNoMatrix ||
        ref.read(sessionStateProvider).value == WeftSessionState.loggedOut) {
      return null;
    }
    return ref.read(matrixSessionProvider).endedSession?.userId ?? _account;
  }

  /// Beside the inbox on a wide screen when the kept link came.
  String? _selectedAtKeep;

  /// That something waits for a sign-in was said, and may still be on screen.
  bool _saidWaiting = false;

  void _keep<T extends Object>(Kept<T> kept, T item, {DateTime? since}) {
    kept.keep(
      item,
      account: ref.read(sessionSignedInProvider) ? _account : null,
      since: since,
      fromNobody: _nobodyHere,
    );
    _tellKept(ref.read(sessionStateProvider).value);
  }

  /// Says that what is kept opens after signing in, when [state] is that
  /// nobody is signed in and it was not said yet.
  void _tellKept(WeftSessionState? state) {
    bool untold(Kept<Object> kept) => switch (state) {
      WeftSessionState.loggedOut => kept.signedOut(),
      WeftSessionState.softLoggedOut => kept.sessionEnded(
        ref.read(matrixSessionProvider).endedSession?.userId,
      ),
      _ => false,
    };
    final link = untold(_keptLink);
    final share = untold(_keptShare);
    if (!link && !share) return;
    // The page that says so may only be on its way.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = _navigatorKey.currentContext;
      if (context == null || !context.mounted) return;
      final samples = ref.read(sampleChatsHandleProvider);
      if (samples.isOpen) return samples.explain();
      final l10n = context.l10n;
      _saidWaiting = true;
      showWeftMessage(
        context,
        share ? l10n.shareWaitsForSignIn : l10n.linkOpensSignedIn,
      );
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Opens what is kept if its time has come: not over a page the user has
  /// opened meanwhile, but when they are back at the inbox. A link does not
  /// take the place of a chat opened beside the inbox either.
  void _openKept() {
    if (_keptLink.item == null && _keptShare.item == null) return;
    bool atInbox() => _navigatorKey.currentState?.canPop() == false;
    if (!_canOpen || !atInbox()) return;
    final context = _navigatorKey.currentContext;
    if (context == null) return;
    if (_saidWaiting) {
      _saidWaiting = false;
      // That it waits is no longer so, if the note is still up.
      ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();
    }
    if (_keptShare.take(_account) case final share?) _handleShare(share);
    // Not under the share's sheet, but once that is closed.
    if (!atInbox()) return;
    final beside = ref.read(selectedChatProvider);
    if (beside != null && beside != _selectedAtKeep) return;

    final fromNobody = _keptLink.fromNobody;
    final link = _keptLink.take(_account);
    if (link == null) return;
    // Kept while nobody was signed in, it can be another account's chat.
    final chatId = switch (link) {
      OpenChatLink(:final chatId) => chatId,
      OpenPushedChatLink(:final roomId) => roomId,
      _ => null,
    };
    if (fromNobody &&
        chatId != null &&
        ref.read(chatRepositoryProvider).chatForRoom(chatId) == null) {
      showWeftMessage(context, context.l10n.chatUnavailableNotInInbox);
      return;
    }
    _handleLink(link);
  }

  /// After the page that closed is gone.
  late final _backAtInbox = _PageClosed(() {
    if (_keptLink.item == null && _keptShare.item == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openKept();
    });
    WidgetsBinding.instance.scheduleFrame();
  });

  /// Links from before the stores were open.
  late final _linkHold = LinkHold(ref, _handleLink);

  /// The chat of a tapped push that the inbox does not have yet.
  late final _chatArrival = ChatArrival(
    isThere: (roomId) =>
        ref.read(chatRepositoryProvider).chatForRoom(roomId) != null,
    atInbox: () =>
        _navigatorKey.currentState?.canPop() == false &&
        ref.read(selectedChatProvider) == _selectedAtTap,
    open: (roomId) {
      final navigator = _navigatorKey.currentState;
      if (navigator != null) _openChat(navigator, roomId);
    },
  );

  /// Beside the inbox on a wide screen when the push was tapped.
  String? _selectedAtTap;

  /// Opens the sign-in for the account a notification was about, or the
  /// Bridges screen when it is connected again by now.
  Future<void> _openSignIn(
    NavigatorState navigator,
    OpenSignInLink link,
  ) async {
    if (ref.read(chatsProvider).value == null) {
      _keep(_keptLink, link);
      return;
    }
    final answered = await ref
        .read(signedOutNetworksProvider.notifier)
        .check(link.network, force: true);
    if (!mounted || !navigator.mounted) return;
    final loss = ref
        .read(lostSignInsProvider)
        ?.find(link.network, link.loginId);
    if (loss == null && answered) {
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const BridgesScreen()),
        ),
      );
      return;
    }
    await reconnectNetwork(
      navigator.context,
      ref,
      link.network,
      loginId: link.loginId,
      accountName: loss?.accountName,
      botUserId: loss?.botUserId,
    );
  }

  StreamSubscription<BridgeStateReport>? _bridgeStates;

  /// Follows what the bridges write about their accounts.
  void _startBridgeStates() {
    final lost = ref.read(lostSignInsProvider);
    if (lost == null || _bridgeStates != null) return;
    _bridgeStates = matrixBridgeStates(
      ref.read(matrixSessionProvider).client,
    ).listen((report) => unawaited(lost.report(report)));
    unawaited(lost.sessionReady());
    unawaited(lost.resume());
  }

  Future<void> _recheckLostSignIns() async {
    final losses = ref.read(lostSignInsProvider)?.all ?? const [];
    final connections = ref.read(signedOutNetworksProvider.notifier);
    for (final network in {for (final loss in losses) loss.network}) {
      await connections.check(network, force: true);
    }
  }

  /// Opens the conversation an assistant named, with its words in the
  /// composer and nothing sent.
  ///
  /// The name is what the recogniser heard, so it goes through
  /// `resolveMessageRecipient` — the matching Siri uses — and a conversation is
  /// opened only when the name means exactly one. Otherwise the user picks: the
  /// search opens on the name, and the dictated words go to the clipboard so
  /// choosing the chat does not cost them the message.
  void _compose(NavigatorState navigator, ComposeMessageLink link) {
    final chats = ref.read(chatsProvider).value;
    if (chats == null) {
      _keep(_keptLink, link);
      return;
    }

    switch (resolveMessageRecipient(chats, link.recipient)) {
      case RecipientResolved(:final chat):
        ref.read(composerPrefillProvider).offer(chat.id, link.text);
        _openChat(navigator, chat.id);
      case RecipientAmbiguous() || RecipientNotFound():
        _composeUnclear(navigator, link);
    }
  }

  /// No one conversation to write to: the search opens on the recipient, and
  /// the text waits in the clipboard.
  void _composeUnclear(NavigatorState navigator, ComposeMessageLink link) {
    navigator.popUntil((route) => route.isFirst);
    if (link.recipient.isNotEmpty) {
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => SearchScreen(initialQuery: link.recipient),
          ),
        ),
      );
    }
    if (link.text.isNotEmpty) {
      unawaited(Clipboard.setData(ClipboardData(text: link.text)));
    }
    final l10n = navigator.context.l10n;
    final message = switch ((link.recipient.isEmpty, link.text.isEmpty)) {
      (true, _) => l10n.composeRecipientMissing,
      (false, true) => l10n.composeRecipientUnclear(link.recipient),
      (false, false) => l10n.composeRecipientUnclearCopied(link.recipient),
    };
    ScaffoldMessenger.maybeOf(
      navigator.context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  /// "Message this number" from another app: the SMS chat with it, or the
  /// search when there is none yet. Never matched by name, as [_compose]
  /// does: a number inside a chat's title is not that person's number.
  Future<void> _composeSms(
    NavigatorState navigator,
    ComposeSmsLink link,
  ) async {
    if (ref.read(chatsProvider).value == null) {
      _keep(_keptLink, link);
      return;
    }
    navigator.popUntil((route) => route.isFirst);
    // Several recipients are a group MMS, which Sennit cannot start.
    if (link.addresses.length != 1) return;

    final address = link.addresses.single;
    final body = link.body ?? '';
    final sms = ref.read(smsRepositoryProvider);
    var roomId = sms?.roomIdForAddress(address);
    if (sms != null && roomId == null) {
      // The link can be what started the app, before the texts were read.
      await sms.refresh();
      if (!mounted || !navigator.mounted) return;
      roomId = sms.roomIdForAddress(address);
    }
    if (roomId == null) {
      _composeUnclear(
        navigator,
        ComposeMessageLink(recipient: address, text: body),
      );
      return;
    }
    final chatId =
        ref.read(chatRepositoryProvider).chatForRoom(roomId)?.id ?? roomId;
    if (body.isNotEmpty) ref.read(composerPrefillProvider).offer(chatId, body);
    _openChat(navigator, chatId);
  }

  /// Goes to a conversation a notification or a link named.
  ///
  /// *Goes to*, not *adds*. This used to push a new screen on every tap, on
  /// top of whatever was there: a notification for the chat already open put
  /// a second copy over the first, three notifications in an afternoon left
  /// three conversations stacked, and Back had to be pressed once for each
  /// before the inbox came back. Now the conversation is what Back leaves to
  /// the inbox from, however it was reached — and where there is a detail
  /// pane, it opens *in* the pane instead of over the whole window.
  void _openChat(NavigatorState navigator, String chatId, {String? eventId}) {
    // The inbox may know this room by another name: a merged contact's rooms
    // answer to `merged:<contact>`, and the screen on top was opened as that.
    var id = chatId;
    try {
      id = ref.read(chatRepositoryProvider).chatForRoom(chatId)?.id ?? chatId;
    } on Object {
      // No repository yet — a cold start. The conversation screen waits for
      // the inbox on its own and re-resolves the id when it arrives.
    }

    final twoPane =
        weftSurface == WeftSurface.mac ||
        MediaQuery.sizeOf(navigator.context).width >= kTwoPaneBreakpoint;
    if (twoPane) {
      navigator.popUntil((route) => route.isFirst);
      ref.read(selectedChatProvider.notifier).select(id);
      if (eventId != null) {
        ref.read(chatJumpProvider.notifier).set((chatId: id, eventId: eventId));
      }
      return;
    }

    final top = topRouteName(navigator);
    // Already open: a plain link has nothing to add. A link to a message in
    // it does — the conversation is opened again, at that message.
    if (eventId == null &&
        (top == chatRouteName(id) || top == chatRouteName(chatId))) {
      return;
    }
    navigator.popUntil((route) => route.isFirst);
    unawaited(navigator.push(chatRoute(id, eventId: eventId)));
  }

  /// A share, from another app or from the iOS Share Extension. One that comes
  /// before there is an inbox to share into is kept like a link: sharing a
  /// photo into a closed Sennit arrives while the session is still starting.
  void _handleShare(SharedPayload payload) {
    final context = _navigatorKey.currentContext;
    if (context == null || !_canOpen) {
      _keep(_keptShare, payload, since: payload.capturedAt);
      return;
    }
    showShareTargetSheet(context, payload);
  }

  @override
  Widget build(BuildContext context) {
    final appearance = ref.watch(appearanceProvider);
    final platformBrightness = MediaQuery.platformBrightnessOf(context);
    // Read once, here, and folded into the theme: every widget below then gets
    // the answer from `context.palette` / `context.motion` rather than each
    // checking `MediaQuery` for itself and half of them forgetting to.
    final highContrast = MediaQuery.highContrastOf(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    // Listened to rather than watched: this starts a service, it does not
    // decide what to draw, and a rebuild must not restart it.
    ref.listen(sessionStateProvider, (previous, next) {
      // A session that began or ended may be another account's.
      ref.invalidate(bridgeAccountProvider);
      // What the bridges last said goes with the account at sign-out.
      if (next.value == WeftSessionState.loggedOut) {
        if (ref.read(storesBootstrapProvider).value case final stores?) {
          LastKnownStates.forget(stores.settings);
        }
      }
      switch (next.value) {
        case WeftSessionState.unverified || WeftSessionState.ready
            when sessionBegins(previous?.value, next.value):
          _nobodyHere = false;
          _keptLink.claim(_account);
          _keptShare.claim(_account);
          unawaited(_startNotifications());
          _startInboxSurfaces();
          // Its own line rather than a step inside `_startNotifications`,
          // which returns early on every platform and mode where there is no
          // notification service to start — and a conversation set to erase
          // itself must not quietly stop doing so because this device does not
          // do notifications.
          ref.read(retentionSweeperProvider)?.start();
          // Downloads past the size limit go, oldest first, once per session.
          unawaited(trimLocalMedia(ref));
          // The chats most likely to be opened next, loaded with their
          // pictures before they are, as far as the setting and the network
          // allow. Not in Sennit Web, whose every fetch goes through the phone.
          if (!kDemoMode && !kIsWeb) ref.read(chatPrefetcherProvider)?.start();
          // Counts what arrives from the start of the session, and learns
          // only while personal memory and automatic learning are on.
          ref.read(memoryLearnerProvider)?.start();
          // One memory per direct chat, and temporary facts gone when their
          // day has passed — on the device, whatever learning is set to.
          ref.read(memoryHousekeeperProvider)?.start();
          // Invitations saved to the device calendar move and go with the
          // chat: a reschedule or a cancellation updates that same event.
          ref.read(inviteCalendarFollowerProvider)?.start();
          unawaited(removeOldEventFiles());
          // Sennit's own calendar on the phone, when the user turned it on:
          // invitations as they come, and a sync now for what changed since.
          ref.read(calendarMirrorFollowerProvider)?.start();
          if (ref.read(calendarMirrorProvider) case final mirror?) {
            unawaited(scheduleCalendarMirrorJob(enabled: mirror.enabled));
          }
          // The to-do list in Apple Reminders, when the user connected it.
          ref.read(reminderSyncProvider)?.start();
          // Held: another session has a repository of its own.
          _uploadingRepository ??= ref.listenManual(
            chatRepositoryProvider,
            (_, repository) => _unsentAttachments.follow(repository),
            fireImmediately: true,
          );
          // And in a Home Assistant list. Held, because another address or
          // token makes a new one, which has to start as well.
          _homeAssistantTodos ??= ref.listenManual(
            homeAssistantTodoSyncProvider,
            (_, sync) => sync?.start(),
            fireImmediately: true,
          );
          // Held, not read once: a listener is what makes the backfill rebuild
          // — and so start — the moment a model or an endpoint is switched on,
          // rather than the next time something happens to ask for it.
          _embeddingBackfill ??= ref.listenManual(
            embeddingBackfillProvider,
            (_, _) {},
          );
          if (!kDemoMode) {
            _deviceSync ??= ref.listenManual(
              deviceSyncRunnerProvider,
              (_, _) {},
            );
          }
          // Every launch, so a purchase that finished while the app was
          // closed is acknowledged and a live subscription re-confirmed.
          unawaited(ref.read(proControllerProvider.notifier).start());
        // Both signed-out states take the out-of-app copies away. `softLoggedOut`
        // is the server having invalidated the token, and until the user
        // re-auths this device is exactly as signed out as the other one —
        // while the shortcuts it published and the snapshot it wrote are both
        // long-lived, sitting in every app's share sheet and on a home screen
        // with contact names on them. They come back on the next publish, which
        // costs a re-auth nothing.
        case WeftSessionState.loggedOut || WeftSessionState.softLoggedOut:
          _stopInboxSurfaces();
          _nobodyHere = next.value == WeftSessionState.loggedOut;
          _tellKept(next.value);
          // Shared to the account that is leaving, and not read yet.
          final leaving =
              _nobodyHere &&
              switch (previous?.value) {
                WeftSessionState.unverified ||
                WeftSessionState.ready ||
                WeftSessionState.softLoggedOut => true,
                _ => false,
              };
          unawaited(
            leaving
                ? ref.read(stagedShareReaderProvider).discardAll()
                : _drainStagedShares(),
          );
          // The account stays with a login the server ended, and so does a
          // reply that waits; signing out takes everything along.
          _pushActions?.stop();
          _pushActions = null;
          if (NotificationPlatform.isIOS &&
              next.value == WeftSessionState.loggedOut) {
            unawaited(const PushActionChannel().clear());
          }
          final lost = ref.read(lostSignInsProvider);
          unawaited(
            next.value == WeftSessionState.softLoggedOut
                ? lost?.sessionEnded()
                : lost?.forget(),
          );
          _embeddingBackfill?.close();
          _embeddingBackfill = null;
          _deviceSync?.close();
          _deviceSync = null;
          _homeAssistantTodos?.close();
          unawaited(ref.read(homeAssistantTodoSyncProvider)?.paused());
          _homeAssistantTodos = null;
          // There is no repository while the next sign-in is still connecting.
          _uploadingRepository?.close();
          _uploadingRepository = null;
          _unsentAttachments.stop();
        case _:
          break;
      }
    });

    // The inbox is up: what waited for it opens.
    ref.listen(signInStepsDoneProvider, (_, done) {
      if (!done) return;
      if (_drainPending) unawaited(_drainStagedShares());
      _openKept();
    });

    // The gate, pushed at the container the moment it changes rather than on
    // the next inbox tick. The settings screen already tells the writer
    // directly — this covers the other ways a gate can move, and is what makes
    // "the switch and the file agree" a property of the app rather than of one
    // screen remembering to call something.
    ref.listen(snapshotSettingsProvider, (_, next) {
      unawaited(ref.read(snapshotWriterProvider).applySettings(next));
    });
    // The same for the extension's preview setting: hiding previews in Sennit
    // hides them in a push that arrives while it is closed, at once.
    ref.listen(
      notificationPolicyProvider,
      (_, _) => _refreshNotificationShare(),
    );
    // And a chat's label or a label's hours, which mute it.
    ref.listen(
      labelSchedulesBookProvider,
      (_, _) => _refreshNotificationShare(),
    );
    ref.listen(keepArchivedProvider, (_, _) => _refreshNotificationShare());
    // And the sounds, once their folder is known.
    ref.listen(
      notificationSoundLibraryProvider,
      (_, _) => _refreshNotificationShare(),
    );
    // Sennit Web: unread chats as a count in the tab's title.
    if (kRemoteClient) {
      ref.listen(attentionChatsProvider, (_, chats) {
        if (chats == null) return;
        showUnreadInTab(
          chats
              .where((c) => c.unreadCount > 0 && !c.muted && !c.archived)
              .length,
        );
      });
    }
    // A browser on this network pressed "Connect" on Sennit Web: ask which
    // number it shows, wherever the user is in the app.
    ref.listen(sennitWebPairingPromptProvider, (previous, next) {
      if (next == null || identical(previous, next)) return;
      final context = _navigatorKey.currentContext;
      if (context == null || !context.mounted) {
        next.choose(null);
        return;
      }
      unawaited(showSennitWebPairingDialog(context, next));
    });

    return MaterialApp(
      // l10n-ignore: the app's own name, never translated.
      title: 'Sennit',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigatorKey,
      navigatorObservers: [_usageStatsObserver, _backAtInbox],
      // The whole of Weft's right-to-left support hangs off these two lines:
      // `Directionality` has no other source, and until they were here every
      // directional layout API downstream was decoration. English first is the
      // fallback — Sennit's own strings are untranslated, so a device set to a
      // locale Weft does not declare gets English text in a left-to-right
      // layout rather than English text mirrored.
      localizationsDelegates: weftLocalizationsDelegates,
      supportedLocales: weftSupportedLocales,
      theme: appearance.themeFor(
        platformBrightness,
        highContrast: highContrast,
        reduceMotion: reduceMotion,
        surface: weftSurface,
        // The two are not the same question, and Windows and Linux are where
        // they part: the touch layout, driven with a mouse.
        pointer: weftHasPointer,
      ),
      // Both above the navigator, and for the same reason: a ringing call
      // appears over whatever route is open — a chat, the settings, a share
      // sheet — and the minimised call bar survives navigating away from the
      // call screen, while Cmd+F has to reach search from a settings screen as
      // much as from the inbox. Both take the navigator key rather than a
      // context because everything above the navigator is outside it.
      builder: (context, child) {
        // The first place under `Localizations`, and therefore the first place
        // that knows which locale actually resolved. Every `DateFormat` in the
        // app is built without one and reads `Intl.defaultLocale`, so this is
        // what makes a timestamp in an Arabic UI Arabic. Idempotent — it
        // compares before it assigns — which is what makes it safe in a build.
        applyFormattingLocale(Localizations.localeOf(context));
        // And the first place `weft_design` can be handed the app's words:
        // a `ChatTile` draws a preview line and an unread count, and the
        // package has no ARB files of its own to get them from.
        //
        // Text size is the system's times Sennit's own, applied here — under
        // `MediaQuery.fromView`, which would rebuild its data from the view
        // and drop a scaler set above it — so every route, sheet and dialog
        // gets it without asking.
        //
        // "Autoplay GIFs" goes down the same way, so a sticker, a GIF and an
        // avatar in `weft_design` all hold still by the same switch.
        //
        // And the device's 12/24-hour clock, which every time in the app is
        // written with.
        return StatusBarIcons(
          child: DeviceClock(
            child: AppTextScale(
              child: WeftAutoplay(
                enabled: ref.watch(mediaAutoplayProvider),
                child: WeftDesignStringsScope(
                  strings: weftDesignStringsFrom(context.l10n),
                  // Outermost, so nothing below it shows or takes a key while locked.
                  child: AppLockGate(
                    child: ScreenShieldGate(
                      child: ProgramSettingHost(
                        child: WeftMenuBar(
                          navigatorKey: _navigatorKey,
                          child: WeftShortcuts(
                            navigatorKey: _navigatorKey,
                            child: CallOverlay(
                              navigatorKey: _navigatorKey,
                              child: SennitAiLimitNotice(
                                navigatorKey: _navigatorKey,
                                child: child ?? const SizedBox.shrink(),
                              ),
                            ),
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
      },
      home: const AuthGate(),
    );
  }
}

/// Tells [onClosed] of every page, sheet and dialog that goes.
class _PageClosed extends NavigatorObserver {
  _PageClosed(this.onClosed);

  final VoidCallback onClosed;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      onClosed();

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      onClosed();
}
