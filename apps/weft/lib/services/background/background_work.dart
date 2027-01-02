import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_attachments/weft_attachments.dart';

import '../../app/localisation.dart';
import '../attachments/background_upload.dart';
import '../notifications/notification_channels.dart';
import '../notifications/notification_presentation.dart';

/// How long a job runs before anything is shown for it, while the app is in
/// front: a short one never flashes a notification.
const Duration kBackgroundWorkShowAfter = Duration(seconds: 3);

/// A button on the notification that belongs to the one job running.
@immutable
class BackgroundWorkAction {
  const BackgroundWorkAction({required this.job, required this.label});

  /// Which job it stops, for [BackgroundWorkHost.onAction].
  final int job;
  final String label;

  @override
  bool operator ==(Object other) =>
      other is BackgroundWorkAction && other.job == job && other.label == label;

  @override
  int get hashCode => Object.hash(job, label);
}

/// What the background-work notification says right now.
@immutable
class BackgroundWorkStatus {
  const BackgroundWorkStatus({
    required this.title,
    this.detail,
    this.fraction,
    this.lines = const [],
    this.action,
    this.link,
    this.keepAwake = true,
    this.brief = false,
  });

  /// The job the notification is about, or how many there are.
  final String title;

  /// A second line, e.g. how far through a restore is. Null for none.
  final String? detail;

  /// 0..1, or null when the job cannot say how far along it is — which the
  /// notification shows as an indeterminate bar rather than as 0%.
  final double? fraction;

  /// One line per job when there are several; empty for one.
  final List<String> lines;

  /// Cancel or Pause. Only with one job: with several, nobody could tell
  /// which one it stops.
  final BackgroundWorkAction? action;

  /// The `weft://` page a tap opens; null opens the app where it was.
  final String? link;

  /// Whether the phone's processor has to stay on with the screen off.
  final bool keepAwake;

  /// Whether all of it began just now and may be over in a moment: Android
  /// then waits a little before it shows anything.
  final bool brief;

  /// Whole percent, or null for indeterminate.
  ///
  /// What equality is measured in: a restore reports progress per record, and
  /// re-posting the notification for every one of them is thousands of binder
  /// calls a minute for a bar that does not visibly move.
  int? get percent => fraction == null ? null : (fraction! * 100).round();

  @override
  bool operator ==(Object other) =>
      other is BackgroundWorkStatus &&
      other.title == title &&
      other.detail == detail &&
      other.percent == percent &&
      listEquals(other.lines, lines) &&
      other.action == action &&
      other.link == link &&
      other.keepAwake == keepAwake;

  @override
  int get hashCode => Object.hash(
    title,
    detail,
    percent,
    Object.hashAll(lines),
    action,
    link,
    keepAwake,
  );

  @override
  String toString() =>
      'BackgroundWorkStatus($title, $detail, $percent%, $lines)';
}

/// The platform end: posts the status and keeps the process alive while it is
/// up.
abstract interface class BackgroundWorkHost {
  /// Shows [status]. The first call after [stop] is the one that asks the OS
  /// to keep the app running; false when it refused.
  Future<bool> show(BackgroundWorkStatus status);

  /// Takes the notification down and lets the OS suspend the app again.
  Future<void> stop();

  /// Posts one short, silent notification: done, failed or paused.
  Future<void> tell(String title, {String? body, String? link});

  /// Whether something is left to go on with should the app be closed or
  /// ended, for the system to start it again when there is a network — with
  /// [wifiOnly], one that costs nothing. Only Android can.
  Future<void> resumeLater({required bool pending, required bool wifiOnly});

  /// Hears about the button on the notification, about the system ending the
  /// time it gave, and about it giving some again with the app still away.
  void listen({
    required void Function(int job) onAction,
    required void Function() onStopped,
    required void Function() onAllowed,
  });
}

/// How a job ended, which decides what is said about it.
enum BackgroundWorkEnd {
  done,
  failed,

  /// Cancelled, or not worth a word.
  quiet,
}

/// Long-running jobs, and the notification that keeps them alive.
///
/// The one way every long job in the app takes: a model download, a backup, a
/// restore, uploads, the search index. Android freezes a backgrounded app
/// within seconds and kills it soon after, so each of them simply stopped when
/// the user switched away to wait for it. A foreground service is the one
/// thing Android lets an app do about that, and its price is a notification —
/// which is also the right place to say how far along the job is. iOS gives a
/// little time, or from iOS 26 its own display; a desktop needs neither.
///
/// Jobs are counted rather than owning the notification each: a backup
/// started while photos are uploading must not take the notification down
/// when it finishes first.
///
/// See `docs/architecture/long-tasks.md`.
class BackgroundWork {
  BackgroundWork({
    BackgroundWorkHost? host,
    ValueListenable<bool>? inFront,
    this.showAfter = kBackgroundWorkShowAfter,
    bool Function(UploadTask task) sentBySystem =
        NativeBackgroundUploader.isSending,
  }) : _host = host,
       _inFront = inFront,
       _sentBySystem = sentBySystem {
    _host?.listen(
      onAction: _onAction,
      onStopped: _onStopped,
      onAllowed: _onAllowed,
    );
    _inFront?.addListener(_onFrontChanged);
  }

  final BackgroundWorkHost? _host;
  final ValueListenable<bool>? _inFront;
  final bool Function(UploadTask task) _sentBySystem;

  /// See [kBackgroundWorkShowAfter].
  final Duration showAfter;

  final List<BackgroundWorkHandle> _active = [];
  int _nextId = 1;

  BackgroundWorkStatus? _shown;
  Future<void> _pending = Future.value();

  /// The system ended the time it gave, or gave none. Asked again when the
  /// app comes to the front or leaves it, and not in between: asking in the
  /// background is refused each time.
  bool _refused = false;

  BackgroundWorkHandle? _uploads;

  /// The uploads [_uploads] was about, for how it went.
  final Set<String> _uploadIds = {};

  bool get _isInFront => _inFront?.value ?? true;

  /// Whether a job may go on now that the app was left. True on a desktop,
  /// which goes on anyway; elsewhere only while the system has agreed.
  bool get keepsRunning =>
      _isInFront || _host == null || (!_refused && _active.isNotEmpty);

  /// What there is to show now, or null when nothing runs.
  BackgroundWorkStatus? get current => _statusOf([
    for (final job in _active)
      if (job.hosted) job,
  ]);

  static BackgroundWorkStatus? _statusOf(List<BackgroundWorkHandle> jobs) {
    if (jobs.isEmpty) return null;
    final awake = jobs.any((job) => job._keepAwake);
    final brief = jobs.every((job) => !job._due);
    if (jobs case [final job]) {
      final label = job._onStop == null ? null : job._stopLabel;
      return BackgroundWorkStatus(
        title: job._title,
        detail: job._detail,
        fraction: job._fraction,
        action: label == null
            ? null
            : BackgroundWorkAction(job: job.id, label: label),
        link: job._link,
        keepAwake: awake,
        brief: brief,
      );
    }
    final l10n = weftPlatformL10n();
    final known = [for (final job in jobs) ?job._fraction];
    return BackgroundWorkStatus(
      title: l10n.backgroundWorkSeveral(jobs.length),
      // One bar for all of them says something only when all are measured.
      fraction: known.length == jobs.length
          ? known.reduce((a, b) => a + b) / known.length
          : null,
      lines: [
        for (final job in jobs)
          job._fraction == null
              ? job._title
              : '${job._title} · '
                    '${l10n.uploadPercent((job._fraction! * 100).round())}',
      ],
      keepAwake: awake,
      brief: brief,
    );
  }

  /// Starts a job. Every handle must be [BackgroundWorkHandle.end]ed; [run]
  /// does that for you.
  ///
  /// [doneText] and [failedText] are what is said at the end: the first only
  /// when the app is not in front. [onStop] is what the notification's button
  /// does, labelled Cancel unless [stopLabel] says otherwise; leave it out
  /// where stopping halfway is not safe. [tellsPause] says, when the system
  /// ends the job's time, that it goes on with the app — for what the user
  /// started, not for what the app does by itself.
  ///
  /// Not [hosted] is a job the system does itself: nothing is shown or kept
  /// running for it, only its end is told.
  ///
  /// No name of a chat, a person or a file in any of these.
  BackgroundWorkHandle begin(
    String title, {
    String? detail,
    double? fraction,
    String? doneText,
    String? failedText,
    String? link,
    void Function()? onStop,
    String? stopLabel,
    bool tellsPause = false,
    bool keepAwake = true,
    bool hosted = true,
  }) {
    final handle = BackgroundWorkHandle._(
      this,
      _nextId++,
      title,
      detail,
      fraction?.clamp(0.0, 1.0),
      doneText: doneText,
      failedText: failedText,
      link: link,
      onStop: onStop,
      stopLabel: onStop == null
          ? null
          : stopLabel ?? weftPlatformL10n().commonCancel,
      tellsPause: tellsPause,
      keepAwake: keepAwake,
      hosted: hosted,
    );
    _active.add(handle);
    if (_host != null) {
      if (showAfter == Duration.zero) {
        handle._due = true;
      } else {
        handle._wait = Timer(showAfter, () {
          handle._due = true;
          _publish();
        });
      }
    }
    _publish();
    return handle;
  }

  /// Runs [body] as one job, ending it however [body] finishes. An error for
  /// which [isCancel] says yes is the user's own doing and is not reported.
  Future<T> run<T>(
    String title,
    Future<T> Function(BackgroundWorkHandle job) body, {
    String? doneText,
    String? failedText,
    String? link,
    void Function()? onStop,
    bool tellsPause = false,
    bool Function(Object error)? isCancel,
  }) async {
    final job = begin(
      title,
      doneText: doneText,
      failedText: failedText,
      link: link,
      onStop: onStop,
      tellsPause: tellsPause,
    );
    try {
      final result = await body(job);
      job.end(BackgroundWorkEnd.done);
      return result;
    } on Object catch (error) {
      job.end(
        isCancel?.call(error) ?? false
            ? BackgroundWorkEnd.quiet
            : BackgroundWorkEnd.failed,
      );
      rethrow;
    }
  }

  /// A model's download. [name] is the model's own name, which the settings
  /// show to everybody. Not [hosted] where the system moves the bytes itself
  /// and only the end is worth a word.
  BackgroundWorkHandle beginModelDownload(
    String name, {
    double? fraction,
    required void Function() onStop,
    bool hosted = true,
  }) {
    final l10n = weftPlatformL10n();
    return begin(
      l10n.modelsDownloading(name),
      fraction: fraction ?? 0,
      doneText: l10n.backgroundWorkModelDone(name),
      failedText: l10n.backgroundWorkModelFailed(name),
      link: 'weft://models',
      onStop: onStop,
      hosted: hosted,
    );
  }

  /// See [BackgroundWorkHost.resumeLater].
  Future<void> resumeLater({
    required bool pending,
    required bool wifiOnly,
  }) async {
    try {
      await _host?.resumeLater(pending: pending, wifiOnly: wifiOnly);
    } catch (error) {
      debugPrint('weft: long task not planned: ${error.runtimeType}');
    }
  }

  /// Mirrors the attachment upload queue: one job for as long as anything in
  /// it is still unfinished, its bar the average of their progress. An upload
  /// that is over counts until the message it is for is out: see
  /// [reflectMessages].
  void reflectUploads(List<UploadTask> tasks) {
    _tasks = tasks;
    _reflectSending();
  }

  /// What became of the messages behind the uploads that are over, by the ids
  /// of those: true for one that is out, false for one refused, null for one
  /// on its way. [offline] says that there is no connection.
  void reflectMessages({
    required Map<String, bool?> messages,
    required bool offline,
  }) {
    _offline = offline;
    _messages = {
      for (final MapEntry(:key, :value) in messages.entries)
        if (value == null) key,
    };
    if (_uploads == null) return;
    if (messages.containsValue(true)) _anySent = true;
    if (messages.containsValue(false)) _anyFailed = true;
    _reflectSending();
  }

  List<UploadTask> _tasks = const [];
  Set<String> _messages = const {};
  bool _offline = false;

  /// How the ones that [_uploads] was about and that are over have ended.
  bool _anySent = false;
  bool _anyFailed = false;

  void _reflectSending() {
    final open = [
      for (final task in _tasks)
        if (!task.isTerminal || task.state == UploadState.sent) task,
    ];
    final messages = _messages.difference({for (final task in open) task.id});
    final count = open.length + messages.length;
    if (count == 0) {
      final failed =
          _anyFailed ||
          _tasks.any(
            (task) =>
                task.state == UploadState.failed &&
                _uploadIds.contains(task.id),
          );
      _uploads?.end(
        failed
            ? BackgroundWorkEnd.failed
            : _anySent
            ? BackgroundWorkEnd.done
            : BackgroundWorkEnd.quiet,
      );
      _uploads = null;
      _uploadIds.clear();
      _anySent = _anyFailed = false;
      return;
    }
    _uploadIds.addAll([for (final task in open) task.id]);

    final l10n = weftPlatformL10n();
    final title = l10n.backgroundWorkSendingAttachments(count);
    final fraction =
        open.fold<double>(
          messages.length.toDouble(),
          (sum, task) => sum + task.overallProgress,
        ) /
        count;
    // One the system sends goes on without the app: no pause to speak of.
    final pauses = !open.any(_sentBySystem);
    // Nothing moves before the connection is back, and the phone may sleep.
    final waiting =
        _offline &&
        open.every((task) => task.waiting || task.state == UploadState.sent);
    final uploads = _uploads;
    if (uploads == null) {
      _uploads = begin(
        title,
        detail: waiting ? l10n.modelsWaitsForNetwork : null,
        fraction: fraction,
        doneText: l10n.backgroundWorkUploadsDone,
        failedText: l10n.backgroundWorkUploadsFailed,
        link: 'weft://',
        tellsPause: pauses,
        keepAwake: !waiting,
      );
    } else {
      uploads
        .._title = title
        .._tellsPause = pauses
        .._keepAwake = !waiting;
      uploads.updateDownload(fraction: fraction, waiting: waiting);
    }
  }

  /// Settles once every status change so far has reached the host.
  Future<void> get settled => _pending;

  /// Stops following the app. For the provider.
  void dispose() {
    _inFront?.removeListener(_onFrontChanged);
    for (final job in _active) {
      job._wait?.cancel();
    }
  }

  void _onAction(int id) {
    for (final job in [..._active]) {
      if (job.id == id) job._onStop?.call();
    }
  }

  void _onFrontChanged() {
    // Asked again on every change: a start refused in front may be allowed on
    // the way out, and time that ran out comes back with the app.
    _refused = false;
    _publish();
  }

  void _onAllowed() {
    _refused = false;
    _publish();
  }

  void _onStopped() {
    if (_refused || _active.isEmpty) return;
    _refused = true;
    _shown = null;
    if (_isInFront) return;
    for (final job in _active) {
      if (job._tellsPause) {
        _tell(job._title, body: weftPlatformL10n().backgroundWorkPaused);
      }
    }
  }

  void _end(BackgroundWorkHandle handle, BackgroundWorkEnd how) {
    handle._wait?.cancel();
    if (!_active.remove(handle)) return;
    _publish();
    // Nothing about a job too short to have been shown.
    if (!handle._due) return;
    switch (how) {
      case BackgroundWorkEnd.done:
        if (handle._doneText case final text? when !_isInFront) {
          _tell(text, link: handle._link);
        }
      case BackgroundWorkEnd.failed:
        if (handle._failedText case final text?) {
          _tell(text, link: handle._link);
        }
      case BackgroundWorkEnd.quiet:
        break;
    }
  }

  void _tell(String title, {String? body, String? link}) {
    final host = _host;
    if (host == null) return;
    _pending = _pending.then((_) async {
      try {
        await host.tell(title, body: body, link: link);
      } catch (error) {
        debugPrint('weft: long task notice not posted: ${error.runtimeType}');
      }
    });
  }

  void _publish() {
    final host = _host;
    if (host == null || _refused) return;
    // In front, only what has run a while. Once the app is left everything
    // counts: Android lets a service start only in the moments after that,
    // and holds its notification back for ten seconds on its own.
    final next = _isInFront
        ? _statusOf([
            for (final job in _active)
              if (job._due && job.hosted) job,
          ])
        : current;
    if (next == _shown) return;
    _shown = next;
    // Chained, so a stop can never overtake the show it follows — the
    // notification of a job that already finished staying up forever.
    _pending = _pending.then((_) async {
      try {
        if (next == null) {
          await host.stop();
        } else if (!await host.show(next)) {
          _onStopped();
        }
      } catch (error) {
        // The job runs either way; without the notification it is merely
        // killable again, as it was before.
        debugPrint('weft: long task notification failed: ${error.runtimeType}');
      }
    });
  }
}

/// One running job.
class BackgroundWorkHandle {
  BackgroundWorkHandle._(
    this._owner,
    this.id,
    this._title,
    this._detail,
    this._fraction, {
    required String? doneText,
    required String? failedText,
    required String? link,
    required void Function()? onStop,
    required String? stopLabel,
    required bool tellsPause,
    required bool keepAwake,
    required this.hosted,
  }) : _doneText = doneText,
       _failedText = failedText,
       _link = link,
       _onStop = onStop,
       _stopLabel = stopLabel,
       _tellsPause = tellsPause,
       _keepAwake = keepAwake;

  final BackgroundWork _owner;
  final int id;
  final bool hosted;
  final String? _doneText;
  final String? _failedText;
  final String? _link;
  final void Function()? _onStop;
  final String? _stopLabel;
  bool _tellsPause;
  bool _keepAwake;

  String _title;
  String? _detail;
  double? _fraction;
  bool _ended = false;
  bool _due = false;
  Timer? _wait;

  /// Moves the bar, and optionally the second line. A null [fraction] keeps
  /// the bar where it was; pass [indeterminate] to make it spin instead, and
  /// an empty [detail] to take the second line away.
  void update({String? detail, double? fraction, bool indeterminate = false}) {
    if (_ended) return;
    if (detail != null) _detail = detail.isEmpty ? null : detail;
    if (indeterminate) {
      _fraction = null;
    } else if (fraction != null) {
      _fraction = fraction.clamp(0.0, 1.0);
    }
    _owner._publish();
  }

  /// A download's bar, and under it what it waits for: a network, or with
  /// [forWifi] one that costs nothing.
  void updateDownload({
    double? fraction,
    required bool waiting,
    bool forWifi = false,
  }) {
    final l10n = weftPlatformL10n();
    update(
      fraction: fraction,
      detail: !waiting
          ? ''
          : forWifi
          ? l10n.endpointsOnDeviceWaitsForWifi
          : l10n.modelsWaitsForNetwork,
    );
  }

  /// Finishes the job. Safe to call twice.
  void end([BackgroundWorkEnd how = BackgroundWorkEnd.quiet]) {
    if (_ended) return;
    _ended = true;
    _owner._end(this, how);
  }
}

/// The notification id the background-work notification is posted under.
final int kBackgroundWorkNotificationId = stableNotificationId(
  'weft.background-work',
);

/// Android: `LongTaskService`, a `dataSync` foreground service whose
/// notification is the status.
///
/// The service does no work, it exists for the process priority that comes
/// with it and to keep the processor on with the screen off. The jobs keep
/// running in this isolate, where the database and the Matrix client already
/// are.
class AndroidBackgroundWorkHost implements BackgroundWorkHost {
  AndroidBackgroundWorkHost({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.bostrot.weft/long_tasks';

  final MethodChannel _channel;

  @override
  void listen({
    required void Function(int job) onAction,
    required void Function() onStopped,
    required void Function() onAllowed,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'action':
          onAction(call.arguments as int);
        case 'stopped':
          onStopped();
        case 'allowed':
          onAllowed();
      }
    });
  }

  Map<String, Object?> get _notificationChannel {
    final l10n = weftPlatformL10n();
    return {
      'channelId': kBackgroundChannelId,
      'channelName': l10n.notificationChannelBackground,
      'channelDescription': l10n.notificationChannelBackgroundDescription,
    };
  }

  @override
  Future<bool> show(BackgroundWorkStatus status) async {
    final percent = status.percent;
    return await _channel.invokeMethod<bool>('show', {
          ..._notificationChannel,
          'id': kBackgroundWorkNotificationId,
          'title': status.title,
          'text': [
            ?status.detail,
            if (percent != null) weftPlatformL10n().uploadPercent(percent),
          ].join(' · '),
          'percent': percent,
          'lines': status.lines,
          'actionId': status.action?.job,
          'actionLabel': status.action?.label,
          'link': status.link,
          'keepAwake': status.keepAwake,
          'brief': status.brief,
        }) ??
        false;
  }

  @override
  Future<void> stop() => _channel.invokeMethod<void>('stop');

  @override
  Future<void> resumeLater({required bool pending, required bool wifiOnly}) =>
      _channel.invokeMethod<void>('resumeLater', {
        'pending': pending,
        'wifiOnly': wifiOnly,
      });

  @override
  Future<void> tell(String title, {String? body, String? link}) =>
      _channel.invokeMethod<void>('tell', {
        ..._notificationChannel,
        'id': stableNotificationId('weft.long-task.$title'),
        'title': title,
        'text': body,
        'link': link,
      });
}

/// iOS: the time the system grants a task in progress.
///
/// iOS has nothing like a foreground service. What it does have is
/// `beginBackgroundTask`, about half a minute after the app is left, and from
/// iOS 26 a continued processing task, which goes on for as long as it makes
/// progress and which the system shows itself, with a button to stop it. The
/// Swift end asks for the second and always holds the first.
class IosBackgroundWorkHost implements BackgroundWorkHost {
  IosBackgroundWorkHost({
    MethodChannel? channel,
    FlutterLocalNotificationsPlugin? plugin,
  }) : _channel = channel ?? const MethodChannel(channelName),
       _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  static const String channelName = 'com.bostrot.weft/background_work';

  final MethodChannel _channel;
  final FlutterLocalNotificationsPlugin _plugin;
  bool _started = false;

  @override
  void listen({
    required void Function(int job) onAction,
    required void Function() onStopped,
    required void Function() onAllowed,
  }) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'expired') return;
      _started = false;
      onStopped();
    });
  }

  @override
  Future<bool> show(BackgroundWorkStatus status) async {
    final arguments = {
      'title': status.title,
      'detail': status.lines.isEmpty
          ? status.detail ?? ''
          : status.lines.join(', '),
      'percent': status.percent,
    };
    if (_started) {
      await _channel.invokeMethod<void>('update', arguments);
      return true;
    }
    _started = true;
    await _channel.invokeMethod<void>('begin', arguments);
    return true;
  }

  @override
  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    await _channel.invokeMethod<void>('end');
  }

  @override
  Future<void> resumeLater({
    required bool pending,
    required bool wifiOnly,
  }) async {}

  @override
  Future<void> tell(String title, {String? body, String? link}) => _plugin.show(
    id: stableNotificationId('weft.long-task.$title'),
    title: title,
    body: body,
    notificationDetails: const NotificationDetails(
      iOS: DarwinNotificationDetails(
        presentSound: false,
        interruptionLevel: InterruptionLevel.passive,
      ),
    ),
    payload: link,
  );
}

/// The host for this platform, or null where a backgrounded app keeps running
/// anyway — every desktop.
BackgroundWorkHost? backgroundWorkHostForPlatform() {
  if (kIsWeb) return null;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => AndroidBackgroundWorkHost(),
    TargetPlatform.iOS => IosBackgroundWorkHost(),
    _ => null,
  };
}

/// The app's one [BackgroundWork]. Overridden in tests.
final backgroundWorkProvider = Provider<BackgroundWork>((ref) {
  final host = backgroundWorkHostForPlatform();
  final work = BackgroundWork(
    host: host,
    inFront: host == null ? null : ref.watch(appInForegroundProvider),
  );
  ref.onDispose(work.dispose);
  return work;
});

/// Whether the app is in front of the user, kept current as it comes and goes.
///
/// `inactive` counts as in front — a call banner or the notification shade
/// pulled down over the app — and so does no state at all yet, which is an
/// engine its activity has only just started. Hidden, paused and detached are
/// the background.
final appInForegroundProvider = Provider<ValueListenable<bool>>((ref) {
  bool inFront(AppLifecycleState? state) => switch (state) {
    null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
    AppLifecycleState.hidden ||
    AppLifecycleState.paused ||
    AppLifecycleState.detached => false,
  };
  final foreground = ValueNotifier(
    inFront(WidgetsBinding.instance.lifecycleState),
  );
  final listener = AppLifecycleListener(
    onStateChange: (state) => foreground.value = inFront(state),
  );
  ref.onDispose(() {
    listener.dispose();
    foreground.dispose();
  });
  return foreground;
});
