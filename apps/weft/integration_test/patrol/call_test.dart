import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';
import 'package:weft/services/call/call_service.dart';
import 'package:weft_call/weft_call.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../test/support/call_fixtures.dart' show FakeMediaEngine, offerSdp;
import 'support/support.dart';

/// Placing a call from the app, on a device, with the device's own call stack.
///
///   ./tooling/scripts/e2e.sh --target integration_test/patrol/call_test.dart
///
/// `integration_test/call_test.dart` proves the signalling between two
/// production `CallService`s with fake media; it never touches what a phone
/// adds around a call. This scenario is the caller's half of that on a device:
/// the call button in the conversation, the microphone prompt, the real
/// `flutter_webrtc` engine, Telecom's self-managed connection on Android
/// (CallKit on iOS) and the call's foreground service. A crash anywhere in
/// that path ends the app process, and with it this test.
///
/// The far end is the peer account in this process, with a production
/// `CallService` over a fake engine: the invite has to cross the homeserver and
/// ring there, and the hangup has to come back, but nothing on the peer's side
/// needs a microphone.
void main() {
  patrolTest(
    'a voice call rings the peer, keeps the app alive and hangs up',
    ($) async {
      final scenario = await ChatScenario.start($, title: 'Calling');
      final peer = _Peer(scenario.bob);
      addTearDown(peer.dispose);

      // A message first: a conversation with nothing in it yet can be missing
      // from the inbox, which is what the scenarios that pass all do.
      await scenario.peerSays('call me');
      await openChat($, scenario.room.title);
      await _placeCall($);

      await pollUntil(
        () => peer.state == CallState.ringing,
        reason: 'the invite to ring the peer (was ${peer.state})',
      );

      // The caller's own platform work — Telecom's connection, the foreground
      // service and its notification — runs while the call rings. Seconds of
      // frames here are what give a crash in it the time to happen.
      await _holdOnCallScreen($, const Duration(seconds: 5));

      await $.tap(find.byTooltip('Hang up'));
      await pollUntil(
        () => peer.state == CallState.ended,
        reason: 'the hangup to reach the peer (was ${peer.state})',
      );
      expect(peer.session!.endReason, CallEndReason.remoteHangup);
    },
    config: kWeftPatrolConfig,
    timeout: kScenarioTimeout,
  );

  patrolTest(
    'an answered call moves the app past ringing without a crash',
    ($) async {
      final scenario = await ChatScenario.start($, title: 'Calling');
      final peer = _Peer(scenario.bob);
      addTearDown(peer.dispose);

      // A message first: a conversation with nothing in it yet can be missing
      // from the inbox, which is what the scenarios that pass all do.
      await scenario.peerSays('call me');
      await openChat($, scenario.room.title);
      await _placeCall($);

      await pollUntil(
        () => peer.state == CallState.ringing,
        reason: 'the invite to ring the peer (was ${peer.state})',
      );
      await peer.service.accept();

      // The answer reaches the app's real peer connection. Its SDP is a
      // fixture, so the media may never connect and the app may end the call
      // as failed; what is asserted is that the process survives the answer,
      // the connected report to Telecom and the teardown either way.
      await _holdOnCallScreen($, const Duration(seconds: 5), untilEnded: true);
      if (showing(find.byTooltip('Hang up'))) {
        await $.tap(find.byTooltip('Hang up'));
      }
      await pollUntil(
        () => peer.state == CallState.ended,
        reason: 'the call to end on the peer (was ${peer.state})',
      );
    },
    config: kWeftPatrolConfig,
    timeout: kScenarioTimeout,
  );
}

/// Taps the conversation's call button and answers the microphone prompt.
Future<void> _placeCall(PatrolIntegrationTester $) async {
  await $.tap(find.byIcon(Icons.call_rounded).first);

  // The first call on a fresh install asks for the microphone. Granted rather
  // than denied: the refusal is a sentence on screen, not this path.
  final automator = $.platformAutomator.mobile;
  if (await automator.isPermissionDialogVisible(
    timeout: const Duration(seconds: 5),
  )) {
    await automator.grantPermissionWhenInUse();
  }

  await pumpUntil(
    $,
    () => showing(find.byTooltip('Hang up')),
    within: kUiDeadline,
    reason: 'the call screen to open',
  );
}

/// Keeps pumping frames on the call screen for [hold].
///
/// The app is the process this test runs in, so a native crash fails the test
/// on its own; a call that silently disappeared is caught by the finder.
Future<void> _holdOnCallScreen(
  PatrolIntegrationTester $,
  Duration hold, {
  bool untilEnded = false,
}) async {
  final deadline = DateTime.now().add(hold);
  while (DateTime.now().isBefore(deadline)) {
    await $.pump(const Duration(milliseconds: 200));
    if (!untilEnded) {
      expect(
        showing(find.byTooltip('Hang up')),
        isTrue,
        reason: 'the outgoing call ended on its own while it was ringing',
      );
    }
  }
}

/// The far end: the peer account with a production call service.
class _Peer {
  _Peer(TestAccount account)
    : _signalling = MatrixCallSignalling.forClient(account.client) {
    service = CallService(
      signalling: _signalling,
      iceConfiguration: MatrixTurnServers.forClient(
        account.client,
      ).configuration,
      createEngine: (_) async => engine,
      signals: _signalling.signalsFrom(account.client.onCallEvents.stream),
    );
  }

  final MatrixCallSignalling _signalling;
  final _AudioOnlyEngine engine = _AudioOnlyEngine();
  late final CallService service;

  CallSession? get session => service.state.session;
  CallState? get state => session?.state;

  Future<void> dispose() async {
    await service.dispose();
    await engine.close();
  }
}

/// Answers an audio offer with audio, as `integration_test/call_test.dart`'s
/// engine does — the default fixture answer carries video.
class _AudioOnlyEngine extends FakeMediaEngine {
  @override
  Future<SessionDescription> createAnswer(
    SessionDescription remoteOffer, {
    required bool video,
  }) async {
    await super.createAnswer(remoteOffer, video: video);
    return const SessionDescription.answer(offerSdp);
  }
}
