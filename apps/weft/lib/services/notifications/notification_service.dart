import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';

import '../../app/localisation.dart';

import '../ai/conversation_context.dart';
import 'background_push.dart' show runBackgroundNotificationAction;
import 'notification_channels.dart';
import 'notification_images.dart';
import 'notification_presentation.dart';
import 'notification_sounds.dart';
import 'push_registration.dart';

/// How many of one chat's messages keep a notification of their own.
///
/// Past this the summary counts them instead — which is exactly what
/// [NotificationSummary.hiddenCount] is for. Android collapses a group anyway,
/// but forty posts is forty parcels through the system's notification service
/// and forty rows for whoever expands the group. Matched to
/// [kMaxSummaryLines] so the rows in the shade and the lines in the summary are
/// the same messages.
const int kMaxNotificationsPerChat = kMaxSummaryLines;

/// How many of one chat's messages are *remembered*, posted or not.
///
/// Larger than [kMaxNotificationsPerChat] because the count is not the same
/// question as the row: a chat left unread over a weekend should say "37 new
/// messages" while showing five of them. Bounded all the same — this is memory
/// held for as long as a notification is up, and past a certain point the exact
/// number stops being information.
const int kMaxTrackedNotificationsPerChat = 99;

/// The conversation a test notification belongs to.
///
/// A real id would be better in exactly one respect — the tap would land in a
/// real chat — and worse in every other. Attributing Sennit's own sample text to
/// a friend puts words in their mouth in the shade, counts a message they never
/// sent into their summary, and makes the verdict depend on *their* mute rather
/// than on the settings the user is looking at. So the test gets a conversation
/// of its own; tapping it opens the chat view's unavailable state, which is the
/// one rough edge and is documented rather than hidden.
const String kTestNotificationChatId = 'weft:notification-test';

/// The room behind [kTestNotificationChatId].
///
/// Deliberately not a resolvable room id: `MatrixNotificationSession.lastReadAt`
/// returns null for a room the client has never synced, which is what keeps a
/// test notification from being suppressed as already read.
const String kTestNotificationRoomId = '!notification-test:weft.invalid';

/// What the user did to a notification.
///
/// One type for a tap and for an action because they arrive through the same
/// callback and differ only in whether [actionId] is set. Split into two and the
/// cold-start path has to be written twice.
@immutable
class NotificationActivation {
  const NotificationActivation({
    required this.payload,
    this.actionId,
    this.input,
    this.after,
    this.sendId,
  });

  final NotificationPayload payload;

  /// One of [WeftNotificationActions], or null when the notification body
  /// itself was tapped.
  final String? actionId;

  /// Text typed into an inline reply. Null for every other action.
  final String? input;

  /// The message [input] goes on from, when it is the rest of a long reply
  /// that another client began to send.
  final String? after;

  /// The id another client began to send [input] under.
  final String? sendId;

  bool get isTap => actionId == null;

  @override
  String toString() =>
      'NotificationActivation(${actionId ?? 'tap'} on ${payload.eventId})';
}

/// A conversation notification as the platform shows it; see
/// [NotificationSink.shownConversation].
@immutable
class ShownConversation {
  const ShownConversation({
    required this.title,
    required this.isGroup,
    required this.lines,
  });

  final String title;
  final bool isGroup;

  /// Oldest first.
  final List<ShownLine> lines;
}

/// One line of a [ShownConversation]. A null [senderName] is the user's own.
@immutable
class ShownLine {
  const ShownLine({
    required this.text,
    required this.timestamp,
    this.senderName,
  });

  final String text;
  final DateTime timestamp;
  final String? senderName;

  bool get isOwn => senderName == null;
}

/// Where a rendered notification is actually posted.
///
/// The one seam between Sennit's notification logic and a plugin that needs a
/// device. Everything interesting — which channel, which group, what the body
/// says, whether there should be a summary — is decided above this and arrives
/// as a [NotificationPresentation]; this interface has four methods and no
/// decisions, so a fake of it is four lines and the test that uses it is
/// testing Weft rather than testing `flutter_local_notifications`.
abstract interface class NotificationSink {
  /// Registers channels and categories and starts listening for taps.
  Future<void> initialize(void Function(NotificationActivation) onActivation);

  /// Asks the OS for permission to post at all. True when it is granted, and on
  /// the platforms that do not ask.
  Future<bool> requestPermission();

  Future<void> show(NotificationPresentation presentation);

  /// Publishes the launcher shortcut this conversation's notifications hang
  /// off, so they can become bubbles.
  ///
  /// Android only, and a no-op elsewhere. It is on this interface rather than
  /// called directly because it has to happen *before* the notification that
  /// names the shortcut is posted — Android silently drops the `shortcutId` of
  /// a shortcut that does not exist yet, and a conversation that never bubbles
  /// is a hard failure to notice from a test that cannot see a launcher.
  Future<void> publishConversationShortcut({
    required String id,
    required String chatId,
    required String label,
    required String link,
    String? iconPath,
    bool isGroup = false,
  });

  /// Removes one posted notification. [tag] is Android's, and must match the
  /// one it was posted with or the cancel silently does nothing.
  Future<void> cancel({required int id, String? tag});

  /// The conversation notification showing under [id] and [tag], read back
  /// from the platform; null when none is showing, and on every platform but
  /// Android.
  ///
  /// For redrawing a conversation from a process that did not post it: a
  /// reply sent from the car often runs in a process born for that one
  /// action, with nothing of the thread in memory but what the shade holds.
  Future<ShownConversation?> shownConversation({
    required int id,
    required String tag,
  });

  /// Removes every delivered notification that is for [eventId] and was not
  /// posted under an id of this app's choosing: on iOS, the ones the
  /// notification service extension posted while Sennit was not running, one
  /// per message. A no-op on every other platform, where Sennit posts each
  /// notification itself and [cancel] reaches it.
  Future<void> cancelEvent(String eventId);

  /// The messages delivered notifications are showing, newest first: iOS only,
  /// where the service extension posts them without the app. Empty elsewhere.
  Future<List<ShownEvent>> shownEvents();

  /// The notification that launched the app, if it was launched by one.
  ///
  /// This is the cold-start half of tap routing: a notification tapped while
  /// Weft was not running fires before any Dart is listening, so the platform
  /// holds it until asked — the same shape as `WeftIntents.deliverInitialIntent`
  /// and for the same reason.
  Future<NotificationActivation?> launchActivation();
}

/// One message a delivered notification is showing; see
/// [NotificationSink.shownEvents].
typedef ShownEvent = ({String roomId, String eventId});

/// [NotificationSink] over `flutter_local_notifications`.
class LocalNotificationSink implements NotificationSink {
  LocalNotificationSink({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;

  /// `ios/Runner/NotificationShareChannel.swift`, whose `deliveredEvents` and
  /// `removeDelivered` reach the notifications the service extension posted:
  /// the plugin knows only the ones it posted itself.
  static const MethodChannel _delivered = MethodChannel(
    'com.bostrot.weft/notification_share',
  );

  static const MethodChannel _platform = MethodChannel(
    'com.bostrot.weft/intents',
  );

  @override
  Future<void> initialize(
    void Function(NotificationActivation) onActivation,
  ) async {
    await _plugin.initialize(
      settings: InitializationSettings(
        android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
        // Permission is asked for separately, behind the rationale sheet: the
        // OS gives an app one prompt and spending it during initialisation
        // means spending it before the user has seen a single message.
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          notificationCategories: weftDarwinCategories(),
        ),
        macOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          notificationCategories: weftDarwinCategories(),
        ),
        linux: const LinuxInitializationSettings(defaultActionName: 'Open'),
        windows: const WindowsInitializationSettings(
          appName: 'Sennit',
          appUserModelId: 'com.bostrot.weft',
          // Identifies the COM activation callback. Fixed, because Windows
          // matches a toast's activation against the GUID that posted it: a
          // regenerated one would orphan every notification already in the
          // action centre.
          guid: 'b7f2b2e6-3a4a-4c1e-9f0e-6c9f2b1d5a10',
        ),
      ),
      onDidReceiveNotificationResponse: (response) {
        final activation = activationFor(response);
        if (activation != null) onActivation(activation);
      },
      // Reply and mark read run without opening Sennit — the only kind of
      // action Android Auto, Wear and a locked iPhone can use — so they arrive
      // in an isolate of the plugin's own. Android and iOS only: macOS would
      // start that engine with no plugins registered (its AppDelegate sets no
      // registrant), and the desktops have no headless delivery at all.
      onDidReceiveBackgroundNotificationResponse:
          NotificationPlatform.isAndroid || NotificationPlatform.isIOS
          ? runBackgroundNotificationAction
          : null,
    );

    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      await android.createNotificationChannelGroup(weftMessagesChannelGroup());
      for (final channel in weftNotificationChannels()) {
        await android.createNotificationChannel(channel);
      }
      await android.deleteNotificationChannel(channelId: kLegacyCallsChannelId);
    }
  }

  @override
  Future<bool> requestPermission() async {
    if (!NotificationPlatform.needsPermissionPrompt) return true;

    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }

    final ios = _plugin
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >();
    if (ios != null) {
      return await ios.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          ) ??
          false;
    }

    final macos = _plugin
        .resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin
        >();
    return await macos?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        ) ??
        false;
  }

  @override
  Future<void> show(NotificationPresentation presentation) async {
    await _plugin.show(
      id: presentation.id,
      title: presentation.title,
      body: presentation.body,
      notificationDetails: presentation.details,
      payload: presentation.payload.encode(),
    );
    // Windows and Linux: the user's own sound, played here because the
    // notification itself cannot play a file.
    final sound = presentation.inAppSoundPath;
    if (sound != null) unawaited(NotificationSoundPlayer.instance.alert(sound));
  }

  @override
  Future<void> publishConversationShortcut({
    required String id,
    required String chatId,
    required String label,
    required String link,
    String? iconPath,
    bool isGroup = false,
  }) async {
    if (!NotificationPlatform.isAndroid) return;
    try {
      // The channel `WeftIntents` already owns. A second channel would be a
      // second front door onto the same activity, and this one is only ever
      // invoked on — the handler stays where it is.
      await _platform.invokeMethod<bool>('publishChatShortcut', {
        'id': id,
        // Sent alongside the id because [id] is sanitised and the platform
        // cannot invert it. A Direct Share tap hands back only the id, and a
        // conversation that got its shortcut from a notification rather than
        // from the ranker would otherwise land on the target picker instead of
        // the chat the user just chose by name.
        'chatId': chatId,
        'label': label,
        'link': link,
        'iconPath': iconPath,
        // A group is bound to the assistant as an audience rather than a
        // person, so "message Anna" does not offer the family group.
        'isGroup': isGroup,
      });
    } on MissingPluginException {
      // A platform with no such handler. Notifications still post.
    } on PlatformException {
      // A launcher that refused. Same consequence.
    }
  }

  @override
  Future<void> cancel({required int id, String? tag}) async {
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      await android.cancel(id: id, tag: tag);
      return;
    }
    await _plugin.cancel(id: id);
  }

  @override
  Future<ShownConversation?> shownConversation({
    required int id,
    required String tag,
  }) async {
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android == null) return null;
    try {
      final active = (await android.getActiveNotifications()).where(
        (n) => n.id == id && n.tag == tag,
      );
      if (active.isEmpty) return null;
      final style = await android.getActiveNotificationMessagingStyle(
        id: id,
        tag: tag,
      );
      if (style == null) return null;
      return ShownConversation(
        title: style.conversationTitle ?? active.first.title ?? '',
        isGroup: style.groupConversation ?? false,
        lines: [
          for (final message in style.messages ?? const <Message>[])
            ShownLine(
              text: message.text,
              timestamp: message.timestamp,
              senderName:
                  message.person == null ||
                      message.person!.key == kSelfPersonKey
                  ? null
                  : message.person!.name ?? '',
            ),
        ],
      );
    } on PlatformException catch (error) {
      debugPrint('weft: could not read a shown conversation: $error');
      return null;
    }
  }

  @override
  Future<void> cancelEvent(String eventId) async {
    if (!NotificationPlatform.isIOS) return;
    try {
      await _delivered.invokeMethod<int>('removeDelivered', {
        'eventIds': [eventId],
      });
    } on MissingPluginException {
      // A build without the channel: nothing the extension posted to reach.
    } on PlatformException catch (error) {
      debugPrint('weft: could not remove a delivered notification: $error');
    }
  }

  @override
  Future<List<ShownEvent>> shownEvents() async {
    if (!NotificationPlatform.isIOS) return const [];
    try {
      final rows = await _delivered.invokeListMethod<Object?>(
        'deliveredEvents',
      );
      return [
        for (final row in rows ?? const <Object?>[])
          if (row is Map && row['roomId'] is String && row['eventId'] is String)
            (
              roomId: row['roomId'] as String,
              eventId: row['eventId'] as String,
            ),
      ];
    } on MissingPluginException {
      return const [];
    } on PlatformException catch (error) {
      debugPrint('weft: could not list delivered notifications: $error');
      return const [];
    }
  }

  @override
  Future<NotificationActivation?> launchActivation() async {
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    return activationFor(details.notificationResponse);
  }

  /// What [response] asks for, or null when it carries no payload Sennit
  /// posted. Public for the background isolate, which gets the same response
  /// through a different callback.
  static NotificationActivation? activationFor(NotificationResponse? response) {
    if (response == null) return null;
    final payload = NotificationPayload.decode(response.payload);
    if (payload == null) return null;
    return NotificationActivation(
      payload: payload,
      actionId: response.actionId,
      input: response.input,
    );
  }
}

/// Resolves an avatar URL to a file the platform can draw.
///
/// A file path, because that is what every backend takes — Android wants a
/// bitmap, Linux an icon path, Windows a `file://` URI. Null when there is
/// nothing to draw, which is the ordinary case for a group room and for a
/// bridge ghost whose profile has not backfilled.
typedef NotificationAvatarLoader = Future<String?> Function(String url);

/// The avatar URL of [senderId] in [roomId], already resolved to HTTP, or
/// null; `ChatRepository.avatarUrlFor`, as a function.
typedef SenderAvatarLookup = String? Function(String roomId, String senderId);

/// Downloads notification avatars into the cache directory.
///
/// The URL arriving here has already been through `mxcToThumbnailUrl` — the
/// repository stores the resolved HTTP thumbnail on [Chat.avatarUrl], and
/// `mxcToThumbnailUrl` passes an HTTP URL through untouched — so this handles
/// both shapes with one call and keeps the endpoint-generation decision
/// (`/_matrix/client/v1/media` versus `/_matrix/media/v3`) in the one place
/// that already makes it.
///
/// Cached by URL: a chat that posts twenty notifications in a backfill fetches
/// one avatar, and the same face survives the next launch.
class MatrixNotificationAvatars {
  MatrixNotificationAvatars({
    required Directory cacheDirectory,
    required Map<String, String>? Function(Uri url) headers,
    http.Client? client,
    this.retryAfter = const Duration(minutes: 5),
  }) : _cacheDirectory = cacheDirectory,
       _headers = headers,
       _client = client ?? http.Client();

  final Directory _cacheDirectory;

  /// Asked per fetch, not once: a token refresh replaces them. Given the URL
  /// so that a host other than the homeserver is sent none.
  final Map<String, String>? Function(Uri url) _headers;
  final http.Client _client;
  final Map<String, String?> _resolved = {};

  /// How long a failed fetch is remembered. Not for the rest of the run: a 401
  /// during a token refresh or a 502 while the homeserver restarts would
  /// otherwise cost that face until the app is restarted.
  final Duration retryAfter;
  final Map<String, DateTime> _failedAt = {};

  Future<String?> load(String url) async {
    if (url.isEmpty) return null;
    if (_resolved.containsKey(url)) return _resolved[url];
    final failedAt = _failedAt[url];
    if (failedAt != null && DateTime.now().difference(failedAt) < retryAfter) {
      return null;
    }

    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.scheme.startsWith('mxc')) {
      // An unresolved mxc URI cannot be fetched, and arriving here with one
      // means a caller skipped `mxcToThumbnailUrl`. Failing quietly is right —
      // a notification with initials instead of a face is still a notification.
      return _resolved[url] = null;
    }

    final file = File(
      '${_cacheDirectory.path}/avatar_${stableNotificationId(url)}.img',
    );
    try {
      if (!file.existsSync() && uri.scheme == 'data') {
        // A picture the user gave the chat themselves: nothing to fetch.
        await file.create(recursive: true);
        await file.writeAsBytes(uri.data!.contentAsBytes());
      } else if (!file.existsSync()) {
        final response = await _client.get(uri, headers: _headers(uri));
        if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
          _failedAt[url] = DateTime.now();
          return null;
        }
        await file.create(recursive: true);
        await file.writeAsBytes(response.bodyBytes);
      }
      return _resolved[url] = file.path;
    } on Object catch (error) {
      // A dead socket, a full disk, a 401 from an authenticated media endpoint
      // after a token refresh. None of them is a reason not to notify.
      debugPrint('weft: notification avatar $url could not be loaded: $error');
      _failedAt[url] = DateTime.now();
      return null;
    }
  }

  void dispose() => _client.close();
}

/// Turns notification decisions into notifications on the screen.
///
/// The top of the notification stack and the thinnest part of it. Everything
/// that could be decided without a device already was: `weft_notify` said
/// whether to notify and what it should say, `MatrixNotificationPipeline` fed it
/// events from sync and from push, and [NotificationPresentation] rendered the
/// result down to what each platform's plugin takes. What is left here is the
/// bookkeeping that only makes sense next to a real shade — which notifications
/// are currently posted, when a summary should replace them, and where a tap
/// goes.
///
/// It posts nothing on its own initiative. Nothing here decides; if a message
/// reaches [_post] it is because [evaluateNotification] already said it should.
class WeftNotificationService {
  WeftNotificationService({
    required NotificationSink sink,
    required MatrixNotificationPipeline pipeline,
    ChatForRoom? chatForRoom,
    NotificationAvatarLoader? avatarLoader,
    SenderAvatarLookup? senderAvatarUrl,
    PushTransport? push,
    Stream<WeftMessage>? conversations,
    Stream<MatrixRedaction>? redactions,
    RedactedEventCheck? isRedacted,
    NotificationSoundFile? Function(String chatId)? soundFor,
    NotificationImageLoader? imageLoader,
    bool Function()? appLocked,
    bool? copyAttachments,
  }) : _sink = sink,
       _imageLoader = imageLoader,
       _appLocked = appLocked,
       _copyAttachments =
           copyAttachments ?? (!kIsWeb && (Platform.isIOS || Platform.isMacOS)),
       _pipeline = pipeline,
       _chatForRoom = chatForRoom,
       _avatarLoader = avatarLoader,
       _senderAvatarUrl = senderAvatarUrl,
       _push = push,
       _conversations = conversations,
       _redactions = redactions,
       _isRedacted = isRedacted,
       _soundFor = soundFor;

  final NotificationSink _sink;
  final MatrixNotificationPipeline _pipeline;

  /// The sound file a chat's messages play, the user's own pick; null, or a
  /// file that has gone, plays the default sound.
  final NotificationSoundFile? Function(String chatId)? _soundFor;
  final ChatForRoom? _chatForRoom;
  final NotificationAvatarLoader? _avatarLoader;

  /// The picture a photo, sticker or GIF notification shows; null shows none.
  final NotificationImageLoader? _imageLoader;

  /// Whether the app lock is on, read per message: no pictures then.
  final bool Function()? _appLocked;

  /// Whether a notification's picture is attached as a copy of its own: iOS
  /// and macOS move an attached file into their store, and the cached one is
  /// still needed when the conversation is redrawn.
  final bool _copyAttachments;

  /// A group member's face, which the content does not carry: only a DM's
  /// sender is the chat, and so has the chat's picture.
  final SenderAvatarLookup? _senderAvatarUrl;
  final PushTransport? _push;

  /// Every message the session sees, notified or not.
  ///
  /// Only ever read into [_aiContext] — nothing here decides or posts from it,
  /// which is the invariant this class is built on. It is the same seam the
  /// pipeline and the auto-reply service subscribe to, so the three agree about
  /// what a message is.
  ///
  /// Null is "no conversation context", not an error: a build with no AI
  /// features configured, and the tests that are about the shade.
  final Stream<WeftMessage>? _conversations;

  /// Events redacted on sync — `matrixRedactions`. A reaction taken back, or
  /// a message deleted, before it was seen takes its line or its notification
  /// down with it. Null in most tests.
  final Stream<MatrixRedaction>? _redactions;

  /// Asks the homeserver whether a message was deleted; see
  /// [sweepRedacted]. Null where nothing is asked: the tests that are not
  /// about it.
  final RedactedEventCheck? _isRedacted;

  /// The reaction notifications showing, grouped by the message reacted to,
  /// and the messages notified beside them; see [ReactionLedger].
  final ReactionLedger _reactions = ReactionLedger();

  /// What each reaction group was last decided under — chat, policy, words —
  /// by the message reacted to, so a withdrawal can redraw the row.
  final Map<String, MatrixNotification> _reactionSources = {};

  /// Each reaction's line as a message notification would show it, by the
  /// reaction's event id: what a message from the same person moments later
  /// absorbs it as.
  final Map<String, NotificationContent> _reactionLines = {};

  /// What is currently on screen, per conversation, oldest first.
  ///
  /// Held rather than read back from the platform because
  /// `getActiveNotifications` is Android-only and lossy — it returns the
  /// rendered strings, not the [NotificationContent] a `MessagingStyle` needs
  /// to redraw the thread.
  final Map<String, List<NotificationContent>> _posted = {};

  /// The conversation as the AI features see it, which is neither what the
  /// shade shows nor only what buzzed.
  ///
  /// Three things make it different from [_posted], and each of them was a way
  /// the reply chips ended up being suggested from a single line:
  ///
  /// * It is **longer**. The shade is capped at [kMaxNotificationsPerChat] rows
  ///   because that is what one notification can draw; inheriting that number
  ///   left the model five lines at the very most.
  /// * It survives [dismissChat]. Reading a conversation clears the rows, not
  ///   the fact that the conversation happened.
  /// * It holds [WeftMessage]s from the session's own stream, not the
  ///   notifications that were posted — so it has the user's **own** messages
  ///   in it, and the ones a mute or a read-on-another-device kept out of the
  ///   shade. A model asked to answer "so which one?" in a mentions-only group
  ///   needs the fifty lines that never buzzed.
  ///
  /// Bounded and in memory, the same class and the same bound the auto-reply
  /// buffer uses.
  final ConversationContext<WeftMessage> _aiContext =
      ConversationContext<WeftMessage>();

  /// Avatar file paths by event id, for as long as their notification is up.
  final Map<String, String> _avatars = {};

  /// A group's own picture by chat id: the conversation image in the car.
  final Map<String, String> _groupAvatars = {};

  /// Photo, sticker and GIF pictures by event id, while their line is up.
  final Map<String, NotificationImage> _images = {};

  /// Lines of [_posted] the user wrote: replies sent from a notification.
  final Set<String> _ownLines = {};

  /// Conversations whose notification ends with the user's reply.
  ///
  /// Kept up when the conversation becomes read — answering marks it read,
  /// and the receipt that comes back must not take away the line that shows
  /// the answer went. The next message, or opening the chat, ends it.
  final Set<String> _answered = {};

  /// Serialises [_post]; see [_enqueue].
  Future<void> _queue = Future<void>.value();

  StreamSubscription<MatrixNotification>? _notificationSub;
  StreamSubscription<Map<String, Object?>>? _pushSub;
  StreamSubscription<WeftMessage>? _conversationSub;
  StreamSubscription<MatrixRedaction>? _redactionSub;

  /// Where a tapped notification goes.
  ///
  /// A URL rather than a parsed link, and that is the point: the app hands this
  /// to `WeftLink.parse` — the same function `WeftIntents` feeds — so a
  /// notification tap and an `android.intent.action.VIEW` are the same event by
  /// the time either reaches the navigator. A second router is the failure this
  /// avoids.
  void Function(String link)? onOpenLink;

  /// Where a notification *action* goes. Left unset by this task: reply,
  /// mark-as-read and mute-for-an-hour belong to the notification-actions task,
  /// and the seam is here so that task adds a handler rather than a second
  /// delivery path.
  void Function(NotificationActivation activation)? onAction;

  /// Awaited before a push is decided on; the background sync gate's catch-up
  /// sync, so a paused sync loop still brings the event's room key first.
  Future<void> Function()? beforePush;

  /// Asks for AI answer suggestions for a message just posted, given the
  /// conversation's recent messages (oldest first, the new message last).
  /// Unset, or returning an empty list, means the notification stays as it is.
  ///
  /// The notification never waits for them: it is posted first, and posted
  /// again — quietly, under the same id — with the chips when they come, as
  /// long as it is still showing that message. A self-hosted model that takes
  /// twenty seconds still gets its chips on the row; it used to lose them to
  /// a ten-second hold that also held the notification itself. A
  /// [TimeoutException] is counted as late, anything else as failed; see
  /// [smartReplyStats].
  ///
  /// What is passed is [aiContextFor], not the window drawn in the shade. The
  /// two are different questions: the shade shows as much as a row can hold,
  /// and a model answering "which one?" needs the message that said what the
  /// choices were — which the user may well have already read.
  Future<List<String>> Function(
    NotificationContent content,
    List<WeftMessage> thread,
  )?
  suggestReplies;

  /// The longest the service waits for [suggestReplies] itself, whatever
  /// timeout the callee keeps: the callee's own is the one that should fire.
  Duration suggestionCap = const Duration(seconds: 30);

  /// Chips already written, by the event they answer, so posting the same
  /// message again — a push and the sync behind it, a re-post after a
  /// restart of the service — does not ask the model twice.
  ///
  /// Each with the room of that event and what its chat was made of: written
  /// from another set of rooms, they are not this chat's any more.
  final Map<String, ({List<String> replies, String roomId, String chat})>
  _chipsByEvent = {};

  /// Chips being written, by event: a second post of the message while the
  /// first request runs leaves the update to that one.
  final Map<String, Future<List<String>?>> _chipsPending = {};

  /// How long a chat has to be quiet before its chips are written.
  ///
  /// A burst — four lines typed in a row — is one thing to answer, and the
  /// model runs once for its last message rather than once per line. On a
  /// model on the phone that is the difference between one run and four, each
  /// of them seconds of every big core.
  Duration chipsQuiet = const Duration(seconds: 15);

  /// The chip request waiting out [chipsQuiet], by chat; completed when it is
  /// answered or overtaken by a newer message.
  final Map<String, ({Timer timer, Completer<void> done})> _chipWaits = {};

  /// How the chips have fared since this service started, for the log.
  final SmartReplyStats smartReplyStats = SmartReplyStats();

  /// Notifications currently posted for [groupKey], oldest first.
  @visibleForTesting
  List<NotificationContent> postedFor(String groupKey) =>
      List.unmodifiable(_posted[groupKey] ?? const []);

  /// What [suggestReplies] would be given for [groupKey], oldest first.
  ///
  /// Exposed so a test can assert the bound on what leaves the device without
  /// reaching into the buffer, the way the auto-reply service exposes its
  /// transcript.
  @visibleForTesting
  List<WeftMessage> aiContextFor(String groupKey) {
    final chatForRoom = _chatForRoom;
    return chatForRoom == null
        ? const []
        : _aiContext.ofChat(groupKey, chatForRoom);
  }

  /// What the chat of [roomId] is made of now.
  String _makeUpOf(String roomId) {
    final chat = _chatForRoom?.call(roomId);
    return chat == null
        ? roomId
        : [chat.id, ...chat.roomIds.toList()..sort()].join(' ');
  }

  List<String>? _chipsFor(String eventId) {
    final chips = _chipsByEvent[eventId];
    return chips != null && chips.chat == _makeUpOf(chips.roomId)
        ? chips.replies
        : null;
  }

  /// Takes the suggested replies off what is posted for a chat that was
  /// merged or taken apart since they were written. To be called when the
  /// chats changed.
  void dropStaleChips() {
    final stale = {
      for (final eventId in _chipsByEvent.keys)
        if (_chipsFor(eventId) == null) eventId,
    };
    if (stale.isEmpty) return;
    stale.forEach(_chipsByEvent.remove);
    for (final MapEntry(key: group, value: thread) in _posted.entries) {
      if (thread.isEmpty || !stale.contains(thread.last.eventId)) continue;
      _queue = _queue.then((_) => _redraw(group)).catchError((Object error) {
        debugPrint('weft: could not take reply chips off: $error');
      });
    }
  }

  /// Asks the OS for permission to post notifications.
  ///
  /// Separate from [start] because the OS gives an app exactly *one* prompt —
  /// a second call returns the first answer without showing anything — so it
  /// must be spent deliberately, after the rationale sheet and not during
  /// startup. True on the platforms that never ask.
  Future<bool> requestPermission() => _sink.requestPermission();

  /// Wires everything up and replays a cold-start tap.
  ///
  /// Order matters in one place: the pipeline is started *after* the sink is
  /// initialised, so a message arriving in the first frame has somewhere to be
  /// posted to rather than being decided and dropped.
  Future<void> start() async {
    await _sink.initialize(_onActivation);

    _notificationSub ??= _pipeline.notifications.listen(_enqueue);
    // Before the pipeline starts, so the first message of a cold start is in
    // the conversation buffer by the time it is decided on.
    final conversations = _conversations;
    if (conversations != null) {
      _conversationSub ??= conversations.listen(
        _rememberForAi,
        // A buffer is not worth a crash, and this stream is also the
        // pipeline's: its own listener reports its own failures.
        onError: (Object error) =>
            debugPrint('weft: conversation context stream failed: $error'),
      );
    }
    final redactions = _redactions;
    if (redactions != null) {
      _redactionSub ??= redactions.listen(
        (redaction) => _enqueueTask(() => _withdraw(redaction)),
        onError: (Object error) =>
            debugPrint('weft: redaction stream failed: $error'),
      );
    }
    _pipeline.start();

    final push = _push;
    if (push != null) {
      // A poke that arrives while the app is running. The pipeline dedupes it
      // against the sync path, so a message that arrives both ways is decided
      // once — which is the normal case, not the exception.
      _pushSub ??= push.pushes.listen((data) => unawaited(handlePush(data)));
    }

    final launch = await _sink.launchActivation();
    if (launch != null) _onActivation(launch);
  }

  /// Decides and posts for one push payload.
  ///
  /// Public because the FCM handler is not the only caller — a "send test
  /// notification" button runs a synthetic payload through exactly this path,
  /// which is the point of having one.
  Future<void> handlePush(Map<String, Object?> data) async {
    final payload = MatrixPushPayload.fromJson(data);
    // A clearing push means the unread count dropped — the user read the room
    // somewhere else. It is a dismissal, and treating it as a malformed message
    // is how a notification outlives the message it was for.
    if (payload != null && payload.isClearing) {
      final roomId = payload.roomId;
      if (roomId != null) await dismissRoom(roomId);
      return;
    }
    await beforePush?.call();
    await _pipeline.handlePush(data);
  }

  /// Posts a synthetic message through the real decision path.
  ///
  /// The settings screen's "send test notification": it proves the whole chain
  /// — policy, rendering, channel, the platform's own permission state — in one
  /// press, rather than making the user wait for someone to message them. There
  /// is no shortcut in it. The message goes through [evaluateNotification] with
  /// the live policy and through [NotificationContent.forMessage], and reaches
  /// the shade through the same queue every real notification does, so a test
  /// that appears means real ones will too.
  ///
  /// [network] decides which channel it posts on, so the sound and importance
  /// under test are the ones the user's own messages use. The returned decision
  /// is the point of the button as much as the notification is: a suppression
  /// names the setting responsible, which is a far better answer than a button
  /// that appears to do nothing.
  Future<NotificationDecision> sendTestNotification({
    ChatNetwork network = ChatNetwork.matrix,
    DateTime? now,
  }) {
    final stamp = now ?? DateTime.now();
    final l10n = weftPlatformL10n();
    return _pipeline.handleSynthetic(
      message: WeftMessage(
        // Unique per press: two tests should stack into a thread the way two
        // real messages do, rather than the second silently replacing the
        // first and looking like nothing happened.
        eventId: '\$weft-test-${stamp.microsecondsSinceEpoch}',
        roomId: kTestNotificationRoomId,
        network: network,
        senderId: '@weft-test:weft.invalid',
        senderName: l10n.notificationTestSender,
        timestamp: stamp,
        kind: MessageKind.text,
        isOwn: false,
        body: l10n.notificationTestBody,
      ),
      chat: Chat(
        id: kTestNotificationChatId,
        title: l10n.notificationTestTitle,
        sources: [
          ChatSource(roomId: kTestNotificationRoomId, network: network),
        ],
      ),
    );
  }

  /// Clears every notification posted for [groupKey].
  ///
  /// The chat's, not the room's: reading a merged conversation clears both
  /// legs, because the user read the conversation.
  /// Nothing in [_posted] does not mean nothing in the shade. A poke that
  /// arrived while Sennit was not running is posted by the background isolate,
  /// which keeps its own ledger and takes it with it when it exits — so the
  /// row the user is looking at, and tapped, is very often one this isolate
  /// has no record of. The ids are stable precisely so it can be cancelled
  /// anyway, and cancelling one that was never posted costs nothing.
  Future<void> dismissChat(String groupKey) async {
    await _takeDown(groupKey);
    // Reading the chat is seeing its reactions too.
    for (final group in _reactions.clearChat(groupKey)) {
      await _cancelReactions(group.targetEventId);
    }
  }

  /// Takes [groupKey]'s conversation notification down and forgets its
  /// thread; its reaction rows stay.
  Future<void> _takeDown(String groupKey) async {
    _answered.remove(groupKey);
    _groupAvatars.remove(groupKey);
    final contents = _posted.remove(groupKey) ?? const <NotificationContent>[];
    for (final content in contents) {
      _avatars.remove(content.eventId);
      _images.remove(content.eventId);
      _ownLines.remove(content.eventId);
      // The conversation's one row — and, for notifications posted by builds
      // that keyed per event, each of those too. Cancelling an id that was
      // never posted is a no-op, so the sweep is cheap and the transition
      // leaves nothing behind.
      await _sink.cancel(
        id: stableNotificationId(content.eventId),
        tag: groupKey,
      );
    }
    await _sink.cancel(id: stableNotificationId(groupKey), tag: groupKey);
    await _sink.cancel(
      id: stableNotificationId('summary:$groupKey'),
      tag: 'summary:$groupKey',
    );
  }

  /// Clears [groupKey] because it became read — on another device, or by the
  /// receipt a reply from the notification sent — unless its notification
  /// now ends with that reply; see [_answered].
  Future<void> dismissRead(String groupKey) async {
    if (_answered.contains(groupKey)) return;
    await dismissChat(groupKey);
  }

  /// Clears the notifications belonging to one *source* room, which became
  /// read.
  ///
  /// Only a room id is known at the point a clearing push arrives, and a room
  /// is a leg of a chat. Resolving it through [ChatForRoom] — rather than
  /// keying anything on the room — is what keeps the merged contact one thread.
  Future<void> dismissRoom(String roomId) async {
    final chat = _chatForRoom?.call(roomId);
    if (chat != null) {
      await dismissRead(chat.id);
      return;
    }
    // No chat: fall back to the group keys that hold a notification from this
    // room. Correct for a single-source chat, where the two ids are the same.
    for (final entry in _posted.entries.toList()) {
      if (entry.value.any((c) => c.roomId == roomId)) {
        await dismissRead(entry.key);
      }
    }
  }

  /// Redraws [chatId]'s notification with the user's [reply] as its newest
  /// line, quietly, after a reply from the notification itself went out.
  ///
  /// What Android asks of an app that takes a reply in the shade: the row
  /// shows the answer instead of a spinner, and a watch or the car sees the
  /// conversation continue rather than vanish. The thread comes from this
  /// service when it posted the row, and from the shade itself when a
  /// process born for the action did not. With no row showing there is
  /// nothing to update and nothing is posted: a reply must never bring back a
  /// notification the user had already put away.
  Future<void> showOwnReply(NotificationPayload payload, String reply) {
    final done = Completer<void>();
    _enqueueTask(() async {
      try {
        await _showOwnReply(payload, reply);
      } finally {
        done.complete();
      }
    });
    return done.future;
  }

  Future<void> _showOwnReply(NotificationPayload payload, String reply) async {
    final group = payload.chatId;
    if (group.isEmpty) return;
    // Asked even when this service posted the row: the user may have swiped
    // it away since, which nothing here hears about.
    final shown = await _sink.shownConversation(
      id: stableNotificationId(group),
      tag: group,
    );
    if (shown == null || shown.lines.isEmpty) return;
    final now = clock.now();
    var thread = _posted[group];
    var title = thread?.last.title ?? shown.title;
    final isGroup =
        _chatForRoom?.call(payload.roomId)?.isGroup ?? shown.isGroup;
    if (thread == null || thread.isEmpty) {
      title = shown.title;
      thread = _posted[group] = [
        for (final (index, line) in shown.lines.indexed)
          _line(
            payload,
            eventId: 'shown:$group:$index',
            title: shown.title,
            body: line.text,
            senderName: line.senderName ?? weftPlatformL10n().commonYou,
            at: line.timestamp,
            own: line.isOwn,
          ),
      ];
    }
    final content = _line(
      payload,
      eventId: 'reply:$group:${now.microsecondsSinceEpoch}',
      title: title,
      body: reply,
      senderName: weftPlatformL10n().commonYou,
      at: now,
      own: true,
    );
    thread.add(content);
    if (thread.length > kMaxTrackedNotificationsPerChat) {
      thread.removeRange(0, thread.length - kMaxTrackedNotificationsPerChat);
    }
    _answered.add(group);
    await _sink.show(
      _presentationFor(content, silent: true, update: true, isGroup: isGroup),
    );
  }

  NotificationContent _line(
    NotificationPayload payload, {
    required String eventId,
    required String title,
    required String body,
    required String senderName,
    required DateTime at,
    required bool own,
  }) {
    if (own) _ownLines.add(eventId);
    return NotificationContent(
      eventId: eventId,
      roomId: payload.roomId,
      groupKey: payload.chatId,
      title: title,
      body: body,
      senderName: senderName,
      timestamp: at,
      network: payload.network,
      deepLink: payload.link,
    );
  }

  Future<void> dispose() async {
    await _notificationSub?.cancel();
    await _pushSub?.cancel();
    await _conversationSub?.cancel();
    await _redactionSub?.cancel();
    _notificationSub = null;
    _pushSub = null;
    _conversationSub = null;
    _redactionSub = null;
    _reactions.clear();
    _reactionSources.clear();
    _reactionLines.clear();
    for (final wait in _chipWaits.values) {
      wait.timer.cancel();
      wait.done.complete();
    }
    _chipWaits.clear();
    // Survives a read, not a disposed service: this is where a sign-out or a
    // reconfigured session comes through, and nothing it had seen should
    // outlive it.
    _aiContext.clear();
  }

  /// Completes once every notification decided so far is posted and every
  /// chip request it started has been answered, added or given up on.
  ///
  /// For a process that exists only to post: a headless push engine is
  /// reaped once its handler returns, and returning before the chips came
  /// would post the notification without them every time.
  Future<void> chipsSettled() async {
    await _queue;
    while (_chipsPending.isNotEmpty || _chipWaits.isNotEmpty) {
      await Future.wait([
        ..._chipsPending.values,
        for (final wait in _chipWaits.values) wait.done.future,
      ]);
      // The update joins the queue once its request is answered.
      await _queue;
    }
  }

  /// Posts [notification] as if the pipeline had decided it, past the
  /// pipeline's per-event dedupe — the way a second process or a restarted
  /// pipeline posts a message again.
  @visibleForTesting
  void postForTest(MatrixNotification notification) => _enqueue(notification);

  /// Posts one after another rather than all at once.
  ///
  /// [_post] awaits an avatar download and several plugin calls, and two
  /// messages decided in the same tick would otherwise interleave across those
  /// awaits — appending to one chat's thread out of order, and racing to post
  /// two summaries that each believe they are the latest. A chain is the whole
  /// fix, and it costs nothing: notifications are rare and already asynchronous.
  void _enqueue(MatrixNotification notification) =>
      _enqueueTask(() => _post(notification));

  /// Runs [task] on the same chain as [_post], so a withdrawal cannot overtake
  /// the post of the reaction it withdraws.
  void _enqueueTask(Future<void> Function() task) {
    _queue = _queue.then((_) => task()).catchError((Object error) {
      // A failure to post one notification must not stop the next one: the
      // chain would be permanently broken by a single dead socket.
      debugPrint('weft: could not post a notification: $error');
    });
  }

  /// Files one message under its conversation for the AI features to read.
  ///
  /// Idempotent per event, which is what lets both the stream and [_post] call
  /// it: the same message reaches this twice whenever a push and the sync that
  /// follows it are the same event, and a conversation with the newest line in
  /// it twice reads to a model as someone repeating themselves.
  ///
  /// A message in a room the inbox has not folded into a chat yet is dropped
  /// rather than filed under the room id — the same answer [_post] gives, and
  /// for the same reason: a merged contact's two rooms are one conversation,
  /// and keying on the room would split it.
  void _rememberForAi(WeftMessage message) {
    final chat = _chatForRoom?.call(message.roomId);
    if (chat == null) return;
    final held = _aiContext.of(chat.id);
    if (held.any((held) => held.eventId == message.eventId)) return;
    _aiContext.remember(chat.id, message);
  }

  Future<void> _post(MatrixNotification notification) async {
    final content = notification.content;
    final group = content.groupKey;
    final message = notification.message;

    if (message.isReaction && await _postReaction(notification)) return;

    // Someone wrote again: the conversation is news, not an answered thread.
    _answered.remove(group);

    final avatarUrl =
        content.senderAvatarUrl ??
        _senderAvatarUrl?.call(message.roomId, message.senderId);
    if (avatarUrl != null && avatarUrl.isNotEmpty) {
      final path = await _avatarLoader?.call(avatarUrl);
      if (path != null) _avatars[content.eventId] = path;
    }
    final chat = _chatForRoom?.call(content.roomId);
    final groupAvatarUrl = chat != null && chat.isGroup ? chat.avatarUrl : null;
    if (groupAvatarUrl != null && groupAvatarUrl.isNotEmpty) {
      final path = await _avatarLoader?.call(groupAvatarUrl);
      if (path != null) _groupAvatars[group] = path;
    }

    final image = await _imageFor(notification);
    if (image != null) _images[content.eventId] = image;

    final thread = _posted.putIfAbsent(group, () => []);
    if (!message.isReaction) {
      // A reaction the same person made moments ago is part of what they are
      // saying now: it leaves its own row and becomes a line of this thread,
      // just before the message.
      _reactions.noteMessage(
        chatId: group,
        senderId: message.senderId,
        at: message.timestamp,
      );
      final absorbed = _reactions.takeFor(
        chatId: group,
        senderId: message.senderId,
        at: message.timestamp,
      );
      for (final reaction in absorbed) {
        final line = _reactionLines.remove(reaction.eventId);
        if (line != null) thread.add(line);
      }
      for (final target in {for (final r in absorbed) r.targetEventId}) {
        await _redrawReactions(target);
      }
    }
    thread.add(content);

    // Alongside the shade's own bookkeeping, before the awaits below: an
    // avatar download or a launcher that throws must not be the reason the
    // model forgets a message the shade remembers.
    //
    // Here as well as on the stream because the push path never reaches that
    // stream: a backgrounded app is woken by FCM, the pipeline fetches the
    // event by id, and the sync that would have published it lands seconds
    // later — after the chips for it were asked for. [_rememberForAi] is
    // idempotent per event, so whichever arrives first wins and the other is a
    // no-op.
    _rememberForAi(notification.message);

    if (thread.length > kMaxTrackedNotificationsPerChat) {
      thread.removeRange(0, thread.length - kMaxTrackedNotificationsPerChat);
    }

    // Before the notification that names it: Android drops a `shortcutId`
    // pointing at a shortcut that does not exist, and the conversation loses
    // its bubble with nothing said about it.
    await _sink.publishConversationShortcut(
      id: chatShortcutId(group),
      chatId: group,
      label: content.title,
      link: content.deepLink,
      iconPath: _avatars[content.eventId],
      isGroup: _chatForRoom?.call(content.roomId)?.isGroup ?? false,
    );

    final cached = _chipsFor(content.eventId);
    await _sink.show(
      _presentationFor(
        content,
        silent: notification.isSilent,
        aiReplies: cached ?? const [],
        // A reaction folded into the conversation redraws it without a
        // second alert for what was, in effect, the same reply.
        update: message.isReaction,
        attachmentPath: image == null ? null : await _attachmentCopy(image),
      ),
    );

    final suggest = suggestReplies;
    if (suggest != null && !notification.isSilent && cached == null) {
      // Not awaited: the queue moves on to the next message while the model
      // writes, and the update joins the queue when it is ready.
      _scheduleChips(notification, () => suggest(content, aiContextFor(group)));
    }

    // No per-chat summary any more: the conversation *is* one notification
    // now, and a summary row beside it would say the same thing twice.
  }

  /// Posts [notification] — a reaction to one of the user's messages — as a
  /// row of its own, grouped with the other reactions on the same message.
  ///
  /// False when it is not that, and should be posted as a line of the chat's
  /// message notification instead: the same person sent a message moments
  /// ago, or the notice cannot be grouped (a caller that posted a finished
  /// content without its chat).
  Future<bool> _postReaction(MatrixNotification notification) async {
    final chat = notification.chat;
    final policy = notification.policy;
    if (chat == null || policy == null) return false;
    final notice = ReactionNotice.fromMessage(
      notification.message,
      chat,
      words: notification.words,
      senderAvatarUrl: notification.content.senderAvatarUrl,
    );
    if (notice == null) return false;
    _reactionLines[notice.eventId] = notification.content;
    while (_reactionLines.length > kMaxTrackedNotificationsPerChat * 4) {
      _reactionLines.remove(_reactionLines.keys.first);
    }
    if (_reactions.joinsMessage(notice)) return false;

    final group = _reactions.add(notice);
    _reactionSources[group.targetEventId] = notification;
    await _showReactions(group, notification);
    return true;
  }

  Future<void> _showReactions(
    ReactionGroup group,
    MatrixNotification source, {
    bool update = false,
  }) async {
    final chat = source.chat!;
    final policy = source.policy!;
    final content = reactionNotificationContent(
      group: group,
      chat: chat,
      policy: policy,
      words: source.words,
    );
    final avatarUrl = content.senderAvatarUrl;
    final avatarPath = avatarUrl == null || avatarUrl.isEmpty
        ? null
        : await _avatarLoader?.call(avatarUrl);
    await _sink.show(
      NotificationPresentation.forReactions(
        content: content,
        targetEventId: group.targetEventId,
        sound: policy.reactionsMakeSound && !source.isSilent,
        update: update,
        avatarPath: avatarPath,
      ),
    );
  }

  /// Redraws the reaction row for [targetEventId] as the ledger now has it,
  /// or takes it down when nothing is left.
  Future<void> _redrawReactions(String targetEventId) async {
    final group = _reactions.groupFor(targetEventId);
    final source = _reactionSources[targetEventId];
    if (group == null || source == null) {
      await _cancelReactions(targetEventId);
      return;
    }
    await _showReactions(group, source, update: true);
  }

  Future<void> _cancelReactions(String targetEventId) async {
    _reactionSources.remove(targetEventId);
    final key = reactionNotificationKey(targetEventId);
    await _sink.cancel(id: stableNotificationId(key), tag: key);
  }

  /// A redaction arrived: whatever the event was — a reaction, a message —
  /// it is taken out of the shade.
  Future<void> _withdraw(MatrixRedaction redaction) async {
    await _withdrawReaction(redaction.eventId);
    await _withdrawMessage(redaction);
  }

  /// A redaction arrived for a message: it leaves the conversation's
  /// notification, which is redrawn quietly from the lines left, or taken
  /// down when nothing someone else wrote is left in it.
  ///
  /// The thread this process posted is the first place to look. Failing that
  /// the shade itself: a notification posted by the background engine before
  /// the app started — read back on Android, where its lines carry the time
  /// they were sent and the redaction says when the deleted message was — and,
  /// on iOS, the service extension's notification of that one message.
  Future<void> _withdrawMessage(MatrixRedaction redaction) async {
    final eventId = redaction.eventId;
    _chipsByEvent.remove(eventId);
    _aiContext.removeWhere((message) => message.eventId == eventId);

    for (final MapEntry(key: group, value: thread)
        in _posted.entries.toList()) {
      final index = thread.indexWhere((line) => line.eventId == eventId);
      if (index < 0) continue;
      final wasLast = index == thread.length - 1;
      thread.removeAt(index);
      _avatars.remove(eventId);
      _forgetImage(eventId);
      _ownLines.remove(eventId);
      // Chips being written for the deleted message answer nothing now.
      if (wasLast) _cancelChipWait(group);
      await _redraw(group);
      await _sink.cancelEvent(eventId);
      return;
    }
    await _withdrawShown(redaction);
    await _sink.cancelEvent(eventId);
  }

  /// [_withdrawMessage] for a conversation this process has no thread of:
  /// rebuilt from what the shade shows, without the deleted line.
  Future<void> _withdrawShown(MatrixRedaction redaction) async {
    final roomId = redaction.roomId;
    final sentAt = redaction.sentAt;
    if (roomId == null || sentAt == null) return;
    final chat = _chatForRoom?.call(roomId);
    if (chat == null) return;
    final group = chat.id;
    // A thread here that does not have the message: this process has posted
    // the conversation since, over whatever the shade held before.
    if (_posted[group]?.isNotEmpty ?? false) return;
    final shown = await _sink.shownConversation(
      id: stableNotificationId(group),
      tag: group,
    );
    if (shown == null) return;
    final index = shownLineFor(shown.lines, sentAt);
    if (index == null) return;
    final network = chat.sources
        .firstWhere(
          (source) => source.roomId == roomId,
          orElse: () => chat.sources.isEmpty
              ? ChatSource(roomId: roomId, network: ChatNetwork.matrix)
              : chat.sources.first,
        )
        .network;
    final thread = _posted[group] = [
      for (final (i, line) in shown.lines.indexed)
        if (i != index)
          NotificationContent(
            eventId: 'shown:$group:$i',
            roomId: roomId,
            groupKey: group,
            title: shown.title,
            body: line.text,
            senderName: line.senderName ?? weftPlatformL10n().commonYou,
            timestamp: line.timestamp,
            network: network,
            deepLink: notificationLinkFor(group),
          ),
    ];
    for (final (i, line) in shown.lines.indexed) {
      if (line.isOwn) _ownLines.add('shown:$group:$i');
    }
    if (chat.isGroup) {
      final url = chat.avatarUrl;
      final path = url == null || url.isEmpty
          ? null
          : await _avatarLoader?.call(url);
      if (path != null) _groupAvatars[group] = path;
    }
    if (thread.isEmpty) {
      await _takeDown(group);
      return;
    }
    await _redraw(group, isGroup: chat.isGroup || shown.isGroup);
  }

  /// Posts [group]'s notification again, quietly, as its thread now stands —
  /// or takes it down when no line in it is from someone else.
  Future<void> _redraw(String group, {bool? isGroup}) async {
    final thread = _posted[group];
    if (thread == null ||
        thread.every((line) => _ownLines.contains(line.eventId))) {
      await _takeDown(group);
      return;
    }
    final last = thread.last;
    await _sink.show(
      _presentationFor(
        last,
        silent: true,
        update: true,
        isGroup: isGroup,
        aiReplies: _chipsFor(last.eventId) ?? const [],
      ),
    );
  }

  void _cancelChipWait(String group) {
    final wait = _chipWaits.remove(group);
    if (wait == null) return;
    wait.timer.cancel();
    wait.done.complete();
  }

  /// Takes down the notifications of messages deleted while Sennit was not
  /// running to hear it: on iOS, those the service extension posted, asked of
  /// the homeserver one by one. The newest [limit] only — this runs at every
  /// start and return to the app, and a shade of fifty old notifications is
  /// fifty requests.
  ///
  /// Android needs no sweep: its notifications are posted by an engine that
  /// syncs, and the redaction reaches it — or the app, when it next syncs — on
  /// the stream like any other.
  Future<void> sweepRedacted({int limit = 20}) async {
    final isRedacted = _isRedacted;
    if (isRedacted == null) return;
    final shown = await _sink.shownEvents();
    for (final event in shown.take(limit)) {
      if (!await isRedacted(event.roomId, event.eventId)) continue;
      final done = Completer<void>();
      _enqueueTask(() async {
        try {
          await _withdraw(
            MatrixRedaction(eventId: event.eventId, roomId: event.roomId),
          );
        } finally {
          done.complete();
        }
      });
      await done.future;
    }
  }

  /// A redaction arrived: when it names a reaction showing in the shade, that
  /// reaction is taken out of its row, and the row goes when it was the last.
  Future<void> _withdrawReaction(String eventId) async {
    _reactionLines.remove(eventId);
    final withdrawn = _reactions.withdraw(eventId);
    if (withdrawn == null) return;
    await _redrawReactions(withdrawn.targetEventId);
  }

  /// The picture [notification]'s message shows, when it is a photo, a
  /// sticker or a GIF and nothing private keeps it out; see
  /// [notificationShowsImage]. Null when the download fails or is slow: the
  /// notification then says "Photo", as it always did.
  Future<NotificationImage?> _imageFor(MatrixNotification notification) async {
    final load = _imageLoader;
    if (load == null) return null;
    final allowed = notificationShowsImage(
      notification.message,
      showPreviews: notification.policy?.showPreviews ?? false,
      appLocked: _appLocked?.call() ?? false,
    );
    if (!allowed) return null;
    try {
      return await load(notification.message);
    } on Object {
      return null;
    }
  }

  /// [image] as iOS and macOS attach it: a copy, because they move the file.
  Future<String?> _attachmentCopy(NotificationImage image) async {
    if (!_copyAttachments) return null;
    try {
      final source = File(image.path);
      final name = source.uri.pathSegments.last;
      final copy = await source.copy(
        '${source.parent.path}/attach_${clock.now().microsecondsSinceEpoch}_$name',
      );
      return copy.path;
    } on Object {
      return null;
    }
  }

  /// A deleted message's picture leaves the cache with its line.
  void _forgetImage(String eventId) {
    final image = _images.remove(eventId);
    if (image == null) return;
    try {
      File(image.path).deleteSync();
    } on Object {
      // Gone already, or the cache's pruning will take it.
    }
  }

  /// The conversation's notification as it stands, ending with [content].
  NotificationPresentation _presentationFor(
    NotificationContent content, {
    required bool silent,
    List<String> aiReplies = const [],
    bool update = false,
    bool? isGroup,
    String? attachmentPath,
  }) {
    final thread = _posted[content.groupKey] ?? [content];
    // One notification per conversation, re-posted under the same id with
    // the thread's newest lines — the platform replaces it in place, which
    // is what keeps one chat one row however many messages arrive.
    final windowStart = thread.length - kMaxNotificationsPerChat;
    final visible = thread.sublist(windowStart < 0 ? 0 : windowStart);
    final group =
        isGroup ?? _chatForRoom?.call(content.roomId)?.isGroup ?? false;
    // A DM's picture is the other person's, from their newest line: the
    // newest line of all may be the user's own reply, which has no face.
    final fromOther = thread.reversed
        .where((c) => !_ownLines.contains(c.eventId))
        .map((c) => _avatars[c.eventId])
        .firstWhere((path) => path != null, orElse: () => null);
    return NotificationPresentation.forMessage(
      content: content,
      silent: silent,
      sound: _soundFor?.call(content.groupKey),
      update: update,
      isGroup: group,
      conversation: visible,
      aiReplies: aiReplies,
      conversationAvatarPath: group
          ? _groupAvatars[content.groupKey]
          : fromOther,
      ownEventIds: {
        for (final line in visible)
          if (_ownLines.contains(line.eventId)) line.eventId,
      },
      avatarPaths: {
        for (final entry in _avatars.entries)
          if (visible.any((c) => c.eventId == entry.key))
            entry.key: entry.value,
      },
      images: {
        for (final line in visible) line.eventId: ?_images[line.eventId],
      },
      attachmentPath: attachmentPath,
    );
  }

  /// Asks for [notification]'s chips once its chat has been quiet for
  /// [chipsQuiet]; a newer message in the chat before then takes its place.
  void _scheduleChips(
    MatrixNotification notification,
    Future<List<String>> Function() suggest,
  ) {
    final group = notification.content.groupKey;
    final overtaken = _chipWaits.remove(group);
    if (overtaken != null) {
      overtaken.timer.cancel();
      overtaken.done.complete();
    }
    if (chipsQuiet <= Duration.zero) {
      unawaited(_addChips(notification, suggest));
      return;
    }
    final done = Completer<void>();
    final timer = Timer(chipsQuiet, () {
      if (identical(_chipWaits[group]?.done, done)) _chipWaits.remove(group);
      unawaited(_addChips(notification, suggest).whenComplete(done.complete));
    });
    _chipWaits[group] = (timer: timer, done: done);
  }

  /// Asks for [notification]'s chips and, when they come while its
  /// notification still ends with that message, posts it again with them.
  Future<void> _addChips(
    MatrixNotification notification,
    Future<List<String>> Function() suggest,
  ) async {
    final content = notification.content;
    final eventId = content.eventId;
    // Already being written: that request posts the update.
    if (_chipsPending.containsKey(eventId)) return;
    final madeOf = _makeUpOf(content.roomId);
    final request = _askForChips(suggest);
    _chipsPending[eventId] = request;
    final List<String>? replies;
    try {
      replies = await request;
    } finally {
      unawaited(_chipsPending.remove(eventId));
    }
    if (replies == null || replies.isEmpty) return;
    // Merged or taken apart while the model wrote.
    if (madeOf != _makeUpOf(content.roomId)) return;
    _chipsByEvent[eventId] = (
      replies: replies,
      roomId: content.roomId,
      chat: madeOf,
    );
    while (_chipsByEvent.length > _kChipCacheSize) {
      _chipsByEvent.remove(_chipsByEvent.keys.first);
    }

    _queue = _queue
        .then((_) async {
          // Read, answered or overtaken by a newer message while the model
          // wrote: the chips answer a row that is not there any more.
          final thread = _posted[content.groupKey];
          if (thread == null ||
              thread.isEmpty ||
              thread.last.eventId != eventId) {
            smartReplyStats.record(SmartReplyOutcome.late);
            return;
          }
          await _sink.show(
            _presentationFor(
              content,
              silent: notification.isSilent,
              aiReplies: _chipsFor(eventId) ?? const [],
              update: true,
            ),
          );
          smartReplyStats.record(SmartReplyOutcome.inTime);
        })
        .catchError((Object error) {
          debugPrint('weft: could not add reply chips: $error');
        });
  }

  /// One request for chips, counted: null when it timed out or failed.
  Future<List<String>?> _askForChips(
    Future<List<String>> Function() suggest,
  ) async {
    smartReplyStats.record(SmartReplyOutcome.requested);
    try {
      final replies = await suggest().timeout(suggestionCap);
      if (replies.isEmpty) smartReplyStats.record(SmartReplyOutcome.failed);
      return replies;
    } on TimeoutException {
      smartReplyStats.record(SmartReplyOutcome.late);
      return null;
    } on Object catch (error) {
      debugPrint('weft: reply suggestions failed: $error');
      smartReplyStats.record(SmartReplyOutcome.failed);
      return null;
    }
  }

  void _onActivation(NotificationActivation activation) {
    if (!activation.isTap) {
      onAction?.call(activation);
      return;
    }
    onOpenLink?.call(activation.payload.link);
  }
}

/// Whether the message [eventId] in [roomId] has been deleted;
/// `matrixEventRedacted`, as a function.
typedef RedactedEventCheck =
    Future<bool> Function(String roomId, String eventId);

/// The line of [lines] that is the message sent at [sentAt], or null.
///
/// What a conversation notification read back from the shade can be matched
/// on: its lines carry the text, the sender's name and the time, and the time
/// is the message's own, to the millisecond. The user's own lines never match
/// — a deleted message of theirs was never news.
@visibleForTesting
int? shownLineFor(List<ShownLine> lines, DateTime sentAt) {
  final at = sentAt.millisecondsSinceEpoch;
  for (final (index, line) in lines.indexed) {
    if (!line.isOwn && line.timestamp.millisecondsSinceEpoch == at) {
      return index;
    }
  }
  return null;
}

/// How many messages' chips are kept for a second post of the same message.
const int _kChipCacheSize = 64;

/// What happened to one message's reply chips.
enum SmartReplyOutcome {
  /// The model was asked.
  requested,

  /// The chips were added to the notification.
  inTime,

  /// They came after the model's time was up, or after the notification had
  /// moved on to a newer message or been read.
  late,

  /// The model answered with an error, or with nothing usable.
  failed,
}

/// Counts of [SmartReplyOutcome]s, written to the local log as they change.
///
/// Nothing leaves the device: this is for someone wondering why their model's
/// chips are rare to read in `adb logcat`, not telemetry.
class SmartReplyStats {
  final Map<SmartReplyOutcome, int> _counts = {
    for (final outcome in SmartReplyOutcome.values) outcome: 0,
  };

  int operator [](SmartReplyOutcome outcome) => _counts[outcome]!;

  void record(SmartReplyOutcome outcome) {
    _counts[outcome] = _counts[outcome]! + 1;
    if (outcome != SmartReplyOutcome.requested) debugPrint('weft: $this');
  }

  @override
  String toString() =>
      'smart replies: requested ${this[SmartReplyOutcome.requested]}, '
      'in time ${this[SmartReplyOutcome.inTime]}, '
      'late ${this[SmartReplyOutcome.late]}, '
      'failed ${this[SmartReplyOutcome.failed]}';
}
