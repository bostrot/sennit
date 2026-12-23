import 'dart:async';

import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_notices.dart';
import 'package:weft/services/companion/companion_prompt.dart';
import 'package:weft/services/companion/companion_service.dart';

/// Notifications that only count.
class SilentNotices implements CompanionNotices {
  final scheduled = <CompanionNotice>[];

  @override
  Future<void> show(CompanionNotice notice) async => scheduled.add(notice);
  @override
  Future<void> schedule(CompanionNotice notice) async => scheduled.add(notice);
  @override
  Future<void> cancel() async => scheduled.clear();
}

/// The catalogue's words in one language, as `companionServiceProvider`
/// hands them over.
CompanionWords companionWordsIn(AppL10n l10n) => (
  defaultName: l10n.companionDefaultName,
  intro: l10n.companionIntro,
  noticeTitle: l10n.companionNoticeTitle,
  hiddenBody: l10n.companionNoticeHidden,
);

CompanionResult companionSaid(String text, {bool crisis = false}) => (
  answer: (text: text, remember: const <String>[], crisis: crisis),
  failure: null,
);

/// A model that answers when the test says so, one [Completer] per request.
class SlowModel {
  final asked = <Completer<CompanionResult>>[];
  final conversations = <List<CompanionMessage>>[];

  Future<CompanionResult> write(
    List<CompanionMessage> conversation, {
    String? task,
    bool background = false,
  }) {
    conversations.add(conversation);
    asked.add(Completer());
    return asked.last.future;
  }
}

CompanionService companionService(
  WeftStores stores, {
  required AppL10n l10n,
  required CompanionWriter write,
  CompanionNotices? notices,
  bool Function()? enabled,
  bool reachOut = false,

  /// False leaves out writing first, and the timer it keeps.
  bool active = true,
}) => CompanionService(
  store: stores.settings,
  enabled: enabled ?? () => true,
  write: write,
  notices: notices ?? SilentNotices(),
  words: () => companionWordsIn(l10n),
  mayReachOut: () => reachOut,
  active: active,
);
