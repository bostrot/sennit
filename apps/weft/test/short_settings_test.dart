/// Settings say what they do in one short line.
///
/// Every line under a setting's name, and every paragraph and notice on a
/// settings page, has to fit two rows on a 360 px phone at
/// normal text size, in English and in German, and three in Spanish, French
/// and Portuguese. Longer explanations go behind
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
  // No button beside it where this shows, so it has the room.
  'mcpTunnelUnsupported': 'what to do instead',
  // Notices and paragraphs that stay in full: what leaves the device or the
  // encryption, what a yes covers, what is lost and what it costs.
  'autoReplyExplainer': 'sends by itself, and to whom the chat goes',
  'backupExcludedBody': 'what the file does not hold',
  'backupNoRecoveryWarning': 'what is lost with the passphrase',
  'companionServerHttpWarning': 'others can read along',
  'deviceSyncNotice': 'what leaves the device',
  'endpointsNotice': 'what leaves the encryption',
  'mcpCopyKeyBody': 'the text of a dialog, shown once',
  'personMemoryDetails': 'opens only after a tap',
  'proLicenseDeviceNote': 'what leaves the device',
  'proLicenseNote': 'what it costs',
  'proLicensePausedOffline': 'why it is paused and what to do',
  'quickMessagesExplainer': 'what leaves the device',
  'sennitAiFreeSheetBody': 'what a yes covers',
  'sennitAiFreeSheetLimits': 'what a yes covers',
  'sennitAiRenewalNote': 'what it costs',
  'surfacesNotice': 'what leaves the encryption',
  'usageStatsConsentBody': 'what a yes covers',
  'settingsUsageStatsEarlierNote': 'what is sent',
  'settingsUsageStatsEarlierYes': 'what a yes covers',
  // Sennit Web.
  'sennitWebHeldUp': 'what is broken',
  'sennitWebNotice': 'what leaves the device, and how it is protected',
  'sennitWebNeedsCode': 'what is broken and what to do',
  'sennitWebNewAddressAtOnceHint': 'what is lost',
  'sennitWebNewAddressBody': 'the text of a dialog: what is lost',
  'sennitWebNewAddressFailed': 'what is broken',
  'sennitWebNewAddressNote': 'the text of a dialog: what is lost',
  'sennitWebOldAddressUntil': 'what is lost, and when',
  'sennitWebPairBody': 'who can pair',
  'sennitWebPairPromptBody': 'what has to be read before a yes',
  'sennitWebRelayExplainer': 'what leaves the device',
  'sennitWebServeFailed': 'what is broken',
  'sennitWebServeSubtitle': 'who can reach the app',
  'sennitWebTwoPlaces': 'something may be wrong, and what to do',
  'sennitWebUnpairSubtitle': 'what is lost',
  // Texts.
  'smsMissingPermissions': 'what is broken',
  'smsNoMms': 'what is lost',
  'smsPrivacyNotice': 'what is not encrypted',
  'smsRcsDialogBody': 'the text of a dialog: what is lost',
  'smsRcsMaybeOther': 'what may be lost',
  'smsRcsOffForOther': 'what a yes changes',
  'smsRcsOffForSennit': 'what is lost',
  'smsRcsOnIphone': 'what a message is sent as, and so what it costs',
  'smsRcsUnknown': 'what may be lost',
  'smsRcsWithGoogleMessages': 'what is lost',
  'smsRoleSubtitleIos': 'where messages are kept and what they cost',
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
      .where((f) => f.path.endsWith('.dart'))
      .toList();
  final tile = RegExp(
    r'\b(SwitchListTile|ListTile|MoreTile|RadioListTile<\w+>|tile|'
    r'SettingsSectionHeader|_Header)\(',
  );
  for (final file in files) {
    final settings = file.path.contains('/settings/');
    if (!settings &&
        !file.path.endsWith('_settings.dart') &&
        !file.path.endsWith('todo_screen.dart')) {
      continue;
    }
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
          // 16 of its own, but not in the to-do list's sheet; the others
          // bring 16 and 24.
          : (flush ? 360.0 - (settings ? 4 : 2) * 16 : _card - 16 - 24) -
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
  // Paragraphs and notices, folding or not: plain ones on the settings pages,
  // the others everywhere. Not the text of a dialog, which asks something.
  final paragraph = RegExp(
    r'(?<!content: (?:const )?)\b(ShortText|PrivacyNotice|Text)\(',
  );
  for (final file in files) {
    final source = file.readAsStringSync();
    for (final m in paragraph.allMatches(source)) {
      final open = m.end - 1;
      final call = source.substring(open, _close(source, open) + 1);
      final folds = _argument(call, 'more') != null;
      if (m[1] == 'Text' && !file.path.contains('/settings/')) continue;
      final key = _key.firstMatch(call.split('more:').first);
      if (key == null) continue;
      out.add((
        key: key[1]!,
        width: switch (file.path.split('/').last) {
          _ when m[1] == 'PrivacyNotice' => 274,
          // In a dialog.
          'bridges_screen.dart' => 232,
          'matrix_server_sheet.dart' => 312,
          _ => 360 - 2 * 16,
        },
        header: !RegExp(r'bodyMedium|style: body,').hasMatch(call),
        folds: folds,
        file: file.path,
      ));
    }
  }
  // Put together in the companion's settings, beside a lock.
  for (final key in const [
    'companionPrivacySennitAi',
    'companionPrivacyServer',
    'companionPrivacyOnDevice',
  ]) {
    out.add((
      key: key,
      width: 360 - 2 * 16 - 26,
      header: true,
      folds: true,
      file: 'lib/features/settings/companion_screen.dart',
    ));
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
    // The longer languages get a third row where two are not enough.
    for (final (code, most) in const [
      ('en', 2),
      ('de', 2),
      ('es', 3),
      ('fr', 3),
      ('pt', 3),
    ]) {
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
        if (rows <= most) continue;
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
