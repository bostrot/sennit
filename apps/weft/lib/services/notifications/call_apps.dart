import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_domain/weft_domain.dart';

/// A messenger whose own app is worth keeping for its calls.
///
/// Sennit brings a network's messages, but a call to WhatsApp or Signal still
/// rings in that network's app. The setup worth recommending keeps those apps
/// installed with their message notifications off and their call
/// notifications on: calls ring where they always did, and each message
/// arrives once, in Sennit.
class CallApp {
  const CallApp({
    required this.network,
    required this.packages,
    required this.scheme,
  });

  final ChatNetwork network;

  /// The app's Android package names, the main one first.
  final List<String> packages;

  /// A URL scheme the iOS app registers, to tell whether it is installed.
  /// Listed under `LSApplicationQueriesSchemes` in `Info.plist`.
  final String scheme;
}

/// The networks with calls in their own app, in the order they are listed.
///
/// Every package here is also declared under `<queries>` in the Android
/// manifest; without that, package visibility hides the app and it reads as
/// not installed.
const List<CallApp> kCallApps = [
  CallApp(
    network: ChatNetwork.whatsapp,
    packages: ['com.whatsapp', 'com.whatsapp.w4b'],
    scheme: 'whatsapp',
  ),
  CallApp(
    network: ChatNetwork.signal,
    packages: ['org.thoughtcrime.securesms'],
    scheme: 'sgnl',
  ),
  CallApp(
    network: ChatNetwork.telegram,
    packages: ['org.telegram.messenger', 'org.telegram.messenger.web'],
    scheme: 'tg',
  ),
  CallApp(
    network: ChatNetwork.messenger,
    packages: ['com.facebook.orca'],
    scheme: 'fb-messenger',
  ),
  CallApp(
    network: ChatNetwork.instagram,
    packages: ['com.instagram.android'],
    scheme: 'instagram',
  ),
  CallApp(
    network: ChatNetwork.discord,
    packages: ['com.discord'],
    scheme: 'discord',
  ),
  CallApp(
    network: ChatNetwork.line,
    packages: ['jp.naver.line.android'],
    scheme: 'line',
  ),
];

/// One installed messenger app, with the package its settings open for.
typedef InstalledCallApp = ({CallApp app, String? package});

/// What the platform can say about the other messengers' apps.
///
/// Android can tell which are installed and open each one's notification
/// settings. iOS can tell which are installed but only ever opens Sennit's own
/// settings, so there the steps are text. A desktop has the apps on a phone it
/// cannot see, so every network is listed, as text.
class CallAppSettings {
  const CallAppSettings({
    @visibleForTesting
    MethodChannel channel = const MethodChannel('com.bostrot.weft/intents'),
  }) : _channel = channel;

  final MethodChannel _channel;

  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get _ios =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// Whether [open] can take the user to another app's notification settings.
  bool get canOpen => _android;

  /// The apps of [networks] that are on this device. Empty when the platform
  /// does not answer, so nothing is offered that is not there.
  Future<List<InstalledCallApp>> installed(Set<ChatNetwork> networks) async {
    final apps = [
      for (final app in kCallApps)
        if (networks.contains(app.network)) app,
    ];
    if (apps.isEmpty) return const [];
    if (_android) {
      try {
        final found = await _channel.invokeListMethod<String>(
          'installedPackages',
          {
            'packages': [for (final app in apps) ...app.packages],
          },
        );
        final present = {...?found};
        return [
          for (final app in apps)
            if (app.packages.where(present.contains).firstOrNull
                case final package?)
              (app: app, package: package),
        ];
      } on PlatformException {
        return const [];
      } on MissingPluginException {
        return const [];
      }
    }
    if (_ios) {
      final present = <InstalledCallApp>[];
      for (final app in apps) {
        try {
          if (await canLaunchUrl(Uri.parse('${app.scheme}://'))) {
            present.add((app: app, package: null));
          }
        } on Object {
          // An unanswered question is an app not offered.
        }
      }
      return present;
    }
    return [for (final app in apps) (app: app, package: null)];
  }

  /// Opens Android's notification settings for [package]. False when there is
  /// no such screen to open.
  Future<bool> open(String package) async {
    if (!_android) return false;
    try {
      final opened = await _channel.invokeMethod<bool>(
        'openAppNotificationSettings',
        {'package': package},
      );
      return opened ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}

final callAppSettingsProvider = Provider<CallAppSettings>(
  (ref) => const CallAppSettings(),
);
