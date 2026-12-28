import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_domain/weft_domain.dart';

import 'messenger_link.dart';

/// A way into a messenger that is on this device, or on the web.
class MessengerRoute {
  const MessengerRoute({
    required this.network,
    required this.links,
    this.package,
  });

  final ChatNetwork network;

  /// Never empty, the closest first. The others are for when it fails.
  final List<MessengerLink> links;

  /// The Android app the links are handed to.
  final String? package;

  MessengerReach get reach => links.first.reach;
}

/// Finds out which messengers can be opened here, and opens them.
///
/// On a phone a link only ever goes to the messenger's own app, by its
/// package name on Android and as an app-only link on an iPhone, so an id in
/// it reaches neither a browser nor another app.
class MessengerOpener {
  const MessengerOpener({
    @visibleForTesting
    MethodChannel channel = const MethodChannel('com.bostrot.weft/intents'),
    @visibleForTesting this.canLaunch = canLaunchUrl,
    @visibleForTesting this.launch = _launch,
  }) : _channel = channel;

  final MethodChannel _channel;
  final Future<bool> Function(Uri uri) canLaunch;
  final Future<bool> Function(Uri uri, LaunchMode mode) launch;

  static Future<bool> _launch(Uri uri, LaunchMode mode) =>
      launchUrl(uri, mode: mode);

  static MessengerPlatform get _platform => switch (defaultTargetPlatform) {
    _ when kIsWeb => MessengerPlatform.desktop,
    TargetPlatform.android => MessengerPlatform.android,
    TargetPlatform.iOS => MessengerPlatform.iphone,
    _ => MessengerPlatform.desktop,
  };

  /// The way to [place], or null when nothing here can open it.
  Future<MessengerRoute?> find(
    ChatNetwork network,
    MessengerPlace place,
  ) async {
    final app = kMessengerApps[network];
    if (app == null) return null;
    final links = messengerLinks(network, place, _platform);
    MessengerRoute? route(Iterable<MessengerLink> usable, {String? package}) =>
        usable.isEmpty
        ? null
        : MessengerRoute(
            network: network,
            links: List.unmodifiable(usable),
            package: package,
          );

    switch (_platform) {
      case MessengerPlatform.android:
        for (final package in app.packages) {
          final usable = [
            for (final link in links)
              if (await _call('canOpenInApp', package, link)) link,
          ];
          if (usable.isNotEmpty) return route(usable, package: package);
        }
        return null;
      case MessengerPlatform.iphone:
        return await _installed(app.iosScheme) ? route(links) : null;
      case MessengerPlatform.desktop:
        // A browser cannot tell what is installed.
        final installed = !kIsWeb && await _installed(app.desktopScheme);
        return route(links.where((link) => link.web != installed));
    }
  }

  /// Opens [route]. False when nothing opened.
  Future<bool> open(MessengerRoute route) async {
    for (final link in route.links) {
      final package = route.package;
      if (package != null) {
        if (await _call('openInApp', package, link)) return true;
        continue;
      }
      final uri = link.uri;
      if (uri == null) continue;
      try {
        final appOnly = !link.web && uri.scheme == 'https';
        if (await launch(
          uri,
          appOnly
              ? LaunchMode.externalNonBrowserApplication
              : LaunchMode.externalApplication,
        )) {
          return true;
        }
      } on Object catch (error) {
        // Only the kind: the message can hold the link.
        debugPrint('weft: could not open messenger: ${error.runtimeType}');
      }
    }
    return false;
  }

  Future<bool> _installed(String? scheme) async {
    if (scheme == null) return false;
    try {
      return await canLaunch(Uri.parse('$scheme://'));
    } on Object {
      // An unanswered question is an app not offered.
      return false;
    }
  }

  Future<bool> _call(String method, String package, MessengerLink link) async {
    try {
      return await _channel.invokeMethod<bool>(method, {
            'package': package,
            'uri': link.uri?.toString(),
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}

final messengerOpenerProvider = Provider<MessengerOpener>(
  (ref) => const MessengerOpener(),
);
