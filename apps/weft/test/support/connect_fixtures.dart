import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/services/notifications/call_apps.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A messenger's service with invented answers, for pictures and layout
/// checks of the pages that connect it: it gives the [steps] one by one and
/// then waits.
class ScriptedBridge implements BridgeLoginBackend {
  ScriptedBridge({
    this.steps = const [],
    this.flows = const [],
    this.logins = const [],
    this.supportsCookies = true,
  });

  /// A [LoginStep] to give or a [BridgeException] to throw.
  final List<Object> steps;
  final List<BridgeLoginFlow> flows;
  final List<BridgeLogin> logins;
  int _next = 0;

  Future<LoginStep> _take() {
    if (_next >= steps.length) return Completer<LoginStep>().future;
    return switch (steps[_next++]) {
      final LoginStep step => Future.value(step),
      final Object error => Future.error(error),
    };
  }

  @override
  final bool supportsCookies;

  @override
  bool get acceptsUnlistedFlows => true;

  @override
  bool get waitsOverRequest => false;

  @override
  Future<BridgeWhoami> whoami() async => BridgeWhoami(
    logins: [
      ...logins,
      if (steps.take(_next).contains(connectDone))
        const BridgeLogin(id: '1', state: BridgeLoginState.connected),
    ],
  );

  @override
  Future<List<BridgeLoginFlow>> loginFlows() async => flows;

  @override
  Future<LoginStep> startLogin(String flowId, {String? reloginId}) => _take();

  @override
  Future<LoginStep> submitStep({
    required String loginId,
    required String stepId,
    required String stepType,
    String? txnId,
    Map<String, Object?>? body,
  }) => _take();

  @override
  Future<LoginStep> waitForStep({
    required String loginId,
    required String stepId,
    String? txnId,
  }) => _take();

  @override
  Future<void> cancelLogin(String loginId) async {}

  @override
  Future<void> logout(String loginId) async {}

  @override
  void dispose() {}
}

/// A clipboard that takes what is copied, as on a phone.
void fakeClipboard() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        ..setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

const waFlows = [
  BridgeLoginFlow(id: 'qr', name: 'QR'),
  BridgeLoginFlow(id: 'phone', name: 'Pairing code'),
];

/// An invented number out of the range kept for films and books.
const connectNumber = '+4915155500100';

const askForNumber = LoginStep(
  stepId: 'phone',
  type: LoginStepType.userInput,
  loginId: 'lg',
  fields: [
    LoginInputField(
      id: 'phone',
      type: 'phone_number',
      name: 'Phone number',
      pattern: r'^\+[1-9]\d{6,14}$',
    ),
  ],
);

const showCode = LoginStep(
  stepId: 'code',
  type: LoginStepType.displayAndWait,
  loginId: 'lg',
  displayType: 'code',
  displayData: 'K7QM-3XNP',
);

const showQr = LoginStep(
  stepId: 'qr',
  type: LoginStepType.displayAndWait,
  loginId: 'lg',
  displayType: 'qr',
  displayData: '2@invented-code',
);

const connectDone = LoginStep(
  stepId: 'done',
  type: LoginStepType.complete,
  loginId: 'lg',
);

const codeRanOut = BridgeException(
  'Entering code or scanning QR timed out. Please try again.',
  errorCode: 'FI.MAU.WHATSAPP.LOGIN_TIMEOUT',
);

/// What a server with every messenger publishes, best known first.
const offeredNetworks = [
  ChatNetwork.whatsapp,
  ChatNetwork.signal,
  ChatNetwork.telegram,
  ChatNetwork.instagram,
  ChatNetwork.messenger,
  ChatNetwork.gmessages,
  ChatNetwork.discord,
  ChatNetwork.slack,
  ChatNetwork.linkedin,
  ChatNetwork.bluesky,
];

final offeredBridges = [
  for (final network in offeredNetworks)
    DetectedBridge(
      network: network,
      botUserId: '@${network.id}bot:example.org',
    ),
];

class OnlyWhatsApp extends ConnectedNetworks {
  @override
  Set<ChatNetwork> build() => const {ChatNetwork.whatsapp};
}

const whatsappApp = CallApp(
  network: ChatNetwork.whatsapp,
  packages: ['com.whatsapp'],
  scheme: 'whatsapp',
);

/// A phone with every messenger's own app on it.
class EveryAppHere extends CallAppSettings {
  const EveryAppHere({this.canOpen = true});

  @override
  final bool canOpen;

  @override
  Future<List<InstalledCallApp>> installed(Set<ChatNetwork> networks) async => [
    for (final app in kCallApps)
      if (networks.contains(app.network))
        (app: app, package: canOpen ? app.packages.first : null),
  ];

  @override
  Future<bool> open(String package) async => true;
}
