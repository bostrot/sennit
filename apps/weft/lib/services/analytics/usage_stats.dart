/// Anonymous usage statistics, and only for someone who said yes to them.
///
/// Sennit's own Plausible server (self-hosted, no cookies, no stored IP
/// addresses) is told once a day that the app was opened, which screens are
/// opened and a handful of feature events; after a yes to the question asked
/// now, only what `usage_list.dart` names. What may go out is fixed here, in
/// types rather than in strings: a screen is named after the widget that draws
/// it, never after the chat or person on it, and every event detail is an enum
/// value or a version number. There is no way to pass free text, a room, a
/// user or a message into this file.
library;

import 'package:flutter/widgets.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;

import 'usage_consent.dart';
import 'usage_list.dart';

/// The Plausible server and the site the events are filed under.
const String kUsageStatsServer = 'https://analytics.bostrot.com';
const String kUsageStatsDomain = 'sennit.app';

/// Sends one event. `page` is a path such as `/settings`.
typedef UsageSender =
    Future<void> Function({
      required String name,
      required String page,
      required Map<String, String> props,
    });

/// The one event a day that says a device is in use.
const String kAppOpenedEvent = 'App opened';

/// A page was opened, by the name Plausible knows this under.
const String kPageEvent = 'pageview';

/// The AI features worth counting: the ones a person starts by hand.
enum AiUsage { translate, quickMessage, transcribe }

/// What stopped somebody from connecting a messenger: the four answers they
/// can pick, sent by these names.
enum ConnectObstacle {
  /// A second screen, a number, a password they did not have.
  missing,

  /// The code or the password was not taken.
  code,

  /// It failed, or nothing went on.
  error,

  /// Not sure who can read the chats.
  trust,
}

/// How Pro was bought.
enum ProPurchaseSource { store, licence }

/// Records screens and feature events, as far as [consent] goes.
///
/// It is asked at every event rather than once, so switching the setting off
/// stops the next event, not the next launch.
class UsageStats {
  UsageStats({
    required this.consent,
    required UsageSender send,
    this.props = const {},
  }) : _send = send;

  /// What the user said yes to; nothing where the platform says otherwise.
  final UsageConsent Function() consent;

  /// Whether to ask what stopped somebody from connecting a messenger. Only
  /// with an earlier yes; the question asked now does not name it.
  bool get asksWhatStopped => consent() == UsageConsent.earlier;

  /// The app version and the platform, sent with every event but
  /// [connectStopped].
  final Map<String, String> props;

  final UsageSender _send;

  /// A screen was opened: under its own name with an earlier yes, else as the
  /// kind of page it is, if it is one that is counted.
  void screen(String page) {
    final path = switch (consent()) {
      UsageConsent.none => null,
      UsageConsent.current => UsagePage.of(page)?.path,
      UsageConsent.earlier => page,
    };
    if (path != null) _event(kPageEvent, page: path);
  }

  /// The app was started and shows the chats. An earlier yes had no such
  /// event.
  void started() {
    if (consent() == UsageConsent.current) {
      _event(kPageEvent, page: UsagePage.chatList.path);
    }
  }

  /// This device used Sennit today; see `DailyCount`, which keeps it to once
  /// a day.
  void appOpened({int? systemVersion}) => _event(
    kAppOpenedEvent,
    detail: {'system_version': ?systemVersion?.toString()},
  );

  void bridgeConnected(ChatNetwork network) =>
      _event('Bridge connected', detail: {'network': network.id});

  /// The answer somebody gave to what stopped them. It goes out with nothing
  /// but the two fixed values, not even [props].
  void connectStopped(ChatNetwork network, ConnectObstacle obstacle) => _event(
    'Connect stopped',
    detail: {'network': network.id, 'reason': obstacle.name},
    bare: true,
  );

  void aiUsed(AiUsage feature) =>
      _event('AI used', detail: {'feature': feature.name});

  void deviceSyncOn() => _event('Device sync on');

  void proPurchased(ProPurchaseSource source) =>
      _event('Pro purchased', detail: {'source': source.name});

  void _event(
    String name, {
    String page = '/',
    Map<String, String> detail = const {},
    bool bare = false,
  }) {
    final sent = {if (!bare) ...props, ...detail};
    switch (consent()) {
      case UsageConsent.none:
        return;
      case UsageConsent.current:
        if (!onUsageList(name: name, page: page, props: sent)) return;
      case UsageConsent.earlier:
        break;
    }
    // Statistics never get in the way: a failed send is a lost count.
    _send(name: name, page: page, props: sent).catchError((Object _) {});
  }
}

/// Reports a pageview for each screen pushed onto the navigator.
///
/// Nearly every screen in Sennit is a `MaterialPageRoute` with no name, so a
/// screen is named after the widget its route builds — `ChatView` is
/// `/chat`, `AiSettingsScreen` is `/ai-settings` — which also guarantees a
/// path never carries a room or a user. Dialogs and sheets are not screens
/// and are not counted.
class UsageStatsObserver extends NavigatorObserver {
  UsageStatsObserver(this.stats);

  final UsageStats Function() stats;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _report(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _report(newRoute);

  void _report(Route<dynamic>? route) {
    if (route is! PageRoute) return;
    // The route builds its page in the frame after the push.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final page = usageScreenName(route);
      if (page != null) stats().screen(page);
    });
  }
}

/// The path a route is reported under, or null when it cannot be told.
@visibleForTesting
String? usageScreenName(Route<dynamic> route) {
  // A route's own name is not used: the chat route's carries the chat id.
  if (route.isFirst) return '/';
  if (route is! ModalRoute) return null;
  final type = _pageType(route.subtreeContext);
  return type == null ? null : '/${_kebab(type)}';
}

/// The type name of the first widget the route's builder returned.
///
/// Below the route's subtree context sit the framework's own wrappers — a
/// `Semantics` for every page route — and then whatever the builder made.
String? _pageType(BuildContext? context) {
  if (context is! Element) return null;
  String? found;
  void visit(Element element) {
    if (found != null) return;
    final widget = element.widget;
    if (widget is Semantics || widget is Builder) {
      element.visitChildElements(visit);
      return;
    }
    found = widget.runtimeType.toString();
  }

  context.visitChildElements(visit);
  return found;
}

final _suffix = RegExp(r'(Screen|Page|View)$');
final _wordStart = RegExp('(?<=[a-z0-9])(?=[A-Z])');

/// `AiSettingsScreen` → `ai-settings`, `_PinSetup<int>` → `pin-setup`.
String _kebab(String name) {
  final bare = name
      .replaceAll(RegExp('<.*'), '')
      .replaceAll(RegExp('^_+'), '')
      .replaceAll(_suffix, '');
  return bare.split(_wordStart).join('-').toLowerCase();
}
