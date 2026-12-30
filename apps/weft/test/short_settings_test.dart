/// Settings say what they do in one short line.
///
/// Every line under a setting's name has to fit two rows on a 360 px phone at
/// normal text size, in English and in German. Longer explanations go behind
/// "More" at the end of the line (`lib/app/show_more.dart`), where settings
/// search still finds them.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/settings/settings_details.dart';

import 'support/golden_harness.dart';

/// Lines that may take more than two rows, each with its reason.
///
/// Only for what has to be read before somebody says yes, what is broken and
/// what an unavailable setting is missing. Anything else gets a shorter line
/// and, if it is worth a tap, a `more`.
const _mayBeLonger = <String, String>{
  // What leaves the device, and to whom.
  'companionToolsEncryptedBody': 'encrypted chats go to the AI',
  'deviceSyncSharedBody': 'what a yes to sync shares',
  'integrationsCalendarForAiSubtitle': 'what the AI hears of the calendar',
  'linkPreviewsEncryptedWarning': 'what the homeserver learns',
  'notificationsPushModeSennitDetail': 'what the push gateway sees',
  'notificationsSmartRepliesSubtitle': 'message text goes to the AI',
  'replyRemindersAskAiSubtitle': 'messages go to the AI',
  'todoHaSubtitle': 'what Home Assistant gets, and who sees it',
  'todoRemindersSubtitle': 'what goes through iCloud',
  // What is done in your name, or cannot be undone.
  'companionToolsWriteBody': 'writes to people in your name',
  'backupNewIphoneBody': 'what a new phone would lose',
  'backupRestoreModeReplaceSubtitle': 'deletes what is here',
  'securityCheckSubtitle': 'losing the recovery key',
  'securityKeptBody': 'losing the recovery key',
  'securityYourKeySubtitle': 'losing the recovery key',
  'settingsEncryptionKeyUnsaved': 'losing the recovery key',
  // What is missing, and what to do about it.
  'mcpTunnelUnsupported': 'what to do instead',
  'notificationsPushModeOffDetail': 'how messages arrive without push',
  'notificationsReactionsSoundAndroid': 'where to find it',
  'notificationsSmartRepliesDisabled': 'what is missing',
  'todoHaNeedsSetup': 'what is missing',
  // Being rewritten on other branches; shorten them once those are in.
  'settingsUsageStatsSubtitle': 'bostrot/sennit-basic-numbers',
  'sennitWebRelayExplainer': 'bostrot/sennit-web-new-address',
  'sennitWebServeFailed': 'bostrot/sennit-web-new-address',
  'sennitWebServeSubtitle': 'bostrot/sennit-web-new-address',
  'sennitWebUnpairSubtitle': 'bostrot/sennit-web-new-address',
  'smsRcsOffForOther': 'bostrot/sennit-sms-next',
  'smsRcsOffForSennit': 'bostrot/sennit-sms-next',
  'smsRcsOnIphone': 'bostrot/sennit-sms-next',
  'smsRcsUnknown': 'bostrot/sennit-sms-next',
  'smsRcsWithGoogleMessages': 'bostrot/sennit-sms-next',
  'smsRoleSubtitle': 'bostrot/sennit-sms-next',
  'smsRoleSubtitleIos': 'bostrot/sennit-sms-next',
};

/// One line under a name: its key, and the width it has on a 360 px phone.
typedef _Line = ({
  String key,
  double width,
  bool header,
  bool folds,
  String file,
});

/// 360 less the card's margin on both sides.
const _card = 360.0 - 2 * 12;

/// The index of the bracket that closes the one at [open], past strings and
/// comments.
int _close(String s, int open) {
  var depth = 0;
  for (var i = open; i < s.length; i++) {
    final c = s[i];
    if (c == "'" || c == '"') {
      final quote = c;
      for (i++; s[i] != quote; i++) {
        if (s[i] == r'\') i++;
      }
    } else if (s.startsWith('//', i)) {
      i = s.indexOf('\n', i);
    } else if ('([{'.contains(c)) {
      depth++;
    } else if (')]}'.contains(c)) {
      if (--depth == 0) return i;
    }
  }
  return s.length;
}

/// The part of [call] that belongs to its argument [name], at the top level.
String? _argument(String call, String name) {
  var depth = 0;
  for (var i = 0; i < call.length; i++) {
    final c = call[i];
    if (c == "'" || c == '"') {
      final quote = c;
      for (i++; call[i] != quote; i++) {
        if (call[i] == r'\') i++;
      }
    } else if (call.startsWith('//', i)) {
      i = call.indexOf('\n', i);
    } else if ('([{'.contains(c)) {
      if (depth > 0) {
        i = _close(call, i);
      } else {
        depth++;
      }
    } else if (depth == 1 && call.startsWith('$name:', i)) {
      final start = i + name.length + 1;
      for (var j = start; j < call.length; j++) {
        if ('([{'.contains(call[j])) {
          j = _close(call, j);
        } else if (',)'.contains(call[j])) {
          return call.substring(start, j);
        }
      }
    }
  }
  return null;
}

final _key = RegExp(r'\bl10n\s*\.(\w+)');

List<_Line> _lines() {
  final out = <_Line>[];
  final files = Directory('lib/features')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'));
  final tile = RegExp(
    r'\b(SwitchListTile|ListTile|MoreTile|RadioListTile<\w+>|tile|'
    r'SettingsSectionHeader|_Header)\(',
  );
  for (final file in files) {
    final settings = file.path.contains('/settings/');
    if (!settings && !file.path.endsWith('_settings.dart')) continue;
    final source = file.readAsStringSync();
    for (final m in tile.allMatches(source)) {
      final open = m.end - 1;
      final call = source.substring(open, _close(source, open) + 1);
      final kind = m[1]!;
      final subtitle = _argument(
        call,
        kind == 'MoreTile' ? 'text' : 'subtitle',
      );
      if (subtitle == null) continue;
      final header = kind.endsWith('Header');
      final flush =
          _argument(call, 'contentPadding')?.contains('zero') ?? false;
      final icon =
          kind == 'tile' ||
          _argument(call, 'leading') != null ||
          (kind != 'ListTile' && _argument(call, 'secondary') != null);
      final width = header
          ? 360.0 - 2 * 16
          // A flush row stands in a list with 16 at its sides, on a card with
          // 16 of its own; the others bring 16 and 24.
          : (flush ? 360.0 - 4 * 16 : _card - 16 - 24) -
                (icon ? 40 : 0) -
                switch (kind) {
                  'SwitchListTile' => 60 + 16,
                  'MoreTile' when _argument(call, 'value') != null => 60 + 16,
                  'MoreTile' => 24 + 16,
                  'tile' => 24 + 16,
                  'ListTile' =>
                    _argument(call, 'trailing') == null ? 0 : 24 + 16,
                  _ => 48,
                };
      for (final key in _key.allMatches(subtitle)) {
        out.add((
          key: key[1]!,
          width: width,
          header: header,
          folds: _argument(call, 'more') != null,
          file: file.path,
        ));
      }
    }
  }
  return out;
}

Map<String, String> _catalogue(String code) => {
  for (final e
      in (jsonDecode(File('lib/l10n/app_$code.arb').readAsStringSync())
              as Map<String, dynamic>)
          .entries)
    if (!e.key.startsWith('@')) e.key: e.value as String,
};

/// As it reads, roughly: quotes undoubled, a placeholder as a short word.
String _shown(String message) => message
    .replaceAll("''", "'")
    .replaceAllMapped(RegExp(r'\{(\w+)\}'), (_) => 'Sennit');

void main() {
  setUpAll(loadGoldenFonts);

  testWidgets('a settings line takes at most two rows on a small phone', (
    tester,
  ) async {
    late TextTheme text;
    await pumpWeft(
      tester,
      Builder(
        builder: (context) {
          text = Theme.of(context).textTheme;
          return const SizedBox();
        },
      ),
    );

    final lines = _lines();
    expect(lines.length, greaterThan(100), reason: 'the scan found nothing');
    final tooLong = <String>{};
    final used = <String>{};
    for (final code in const ['en', 'de']) {
      final words = _catalogue(code);
      for (final line in lines) {
        final message = words[line.key];
        // Counts are values, not explanations.
        if (message == null || message.contains(', plural,')) continue;
        final painter = TextPainter(
          text: TextSpan(
            // The arrow is as wide as two letters.
            text: line.folds
                ? '${_shown(message)} ${words['showMore']} mm'
                : _shown(message),
            style: line.header ? text.bodySmall : text.bodyMedium,
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: line.width);
        final rows = painter.computeLineMetrics().length;
        painter.dispose();
        if (rows <= 2) continue;
        if (_mayBeLonger.containsKey(line.key)) {
          used.add(line.key);
          continue;
        }
        tooLong.add('$rows rows, $code, ${line.key}: ${_shown(message)}');
      }
    }
    expect(
      tooLong,
      isEmpty,
      reason:
          'Shorten the line and put the rest behind its `more`:\n'
          '${tooLong.join('\n')}\n',
    );
    expect(
      _mayBeLonger.keys.toSet().difference(used),
      isEmpty,
      reason: 'Short enough by now; take them out of _mayBeLonger.',
    );
  });

  test('settings search knows every folded text of its rows', () {
    final words = _catalogue('en');
    final folded = settingsDetails(
      lookupAppL10n(const Locale('en')),
    ).values.toSet();
    final sources = [
      'lib/features/settings/settings_search.dart',
      'lib/features/greetings/greetings_feature.dart',
      'lib/features/reply_reminders/reply_reminders_feature.dart',
      'lib/features/companion/companion_feature.dart',
    ].map((p) => File(p).readAsStringSync()).join();
    final suffix = RegExp(r'(Subtitle|Body|Intro|Warning)$');
    expect(folded, isNotEmpty);
    expect(
      [
        for (final key in _key.allMatches(sources).map((m) => m[1]!).toSet())
          if (key.contains(suffix))
            if (words['${key.replaceFirst(suffix, '')}More'] case final more?)
              if (!folded.contains(_shown(more))) key,
      ],
      isEmpty,
      reason: 'add them to settingsDetails',
    );
  });
}
