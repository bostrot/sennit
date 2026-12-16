// Lists inside a sentence use the language's own separator.
//
// Every list of names used to be joined with ", " at the call site, so a
// Chinese reader saw "WhatsApp, Signal 和 Telegram" where Chinese writes
// "WhatsApp、Signal 和 Telegram", and an Arabic reader got a Latin comma in
// the middle of right-to-left text. `listSeparator` carries the punctuation
// per language.
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/l10n_labels.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/contact/block_flow.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  const three = [
    ChatNetwork.whatsapp,
    ChatNetwork.signal,
    ChatNetwork.telegram,
  ];

  test('every locale has a separator that is only punctuation and space', () {
    for (final locale in AppL10n.supportedLocales) {
      final separator = lookupAppL10n(locale).listSeparator;
      expect(separator, isNotEmpty, reason: '$locale');
      expect(
        separator,
        isNot(matches(RegExp(r'[\p{L}\p{N}]', unicode: true))),
        reason: '$locale',
      );
    }
  });

  test('three network names use the language\'s separator and its "and"', () {
    expect(
      lookupAppL10n(const Locale('en')).networkNames(three),
      'WhatsApp, Signal and Telegram',
    );
    expect(
      lookupAppL10n(const Locale('de')).networkNames(three),
      'WhatsApp, Signal und Telegram',
    );
    expect(
      lookupAppL10n(const Locale('zh')).networkNames(three),
      'WhatsApp、Signal 和 Telegram',
    );
    expect(
      lookupAppL10n(const Locale('ar')).networkNames(three),
      'WhatsApp، Signal وTelegram',
    );
  });

  test('two names have no separator, only the "and"', () {
    expect(
      lookupAppL10n(
        const Locale('zh'),
      ).networkNames(const [ChatNetwork.whatsapp, ChatNetwork.signal]),
      'WhatsApp 和 Signal',
    );
  });

  test('the block toast lists networks with the language\'s separator', () {
    const outcome = BlockOutcome(
      blockedOnNetwork: [ChatNetwork.whatsapp, ChatNetwork.signal],
    );
    expect(
      blockOutcomeMessage(lookupAppL10n(const Locale('zh')), 'Anna', outcome),
      contains('WhatsApp、Signal'),
    );
    expect(
      blockOutcomeMessage(lookupAppL10n(const Locale('ar')), 'Anna', outcome),
      contains('WhatsApp، Signal'),
    );
    expect(
      blockOutcomeMessage(lookupAppL10n(const Locale('en')), 'Anna', outcome),
      contains('WhatsApp, Signal'),
    );
  });
}
