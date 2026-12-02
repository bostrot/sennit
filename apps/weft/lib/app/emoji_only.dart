import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import 'stores.dart';

/// The most emoji a message may hold and still be drawn large. Past a few the
/// glyphs stop reading as a reaction and start reading as a sentence, and a
/// row of them at heading size would push the conversation off the screen.
const int kEmojiOnlyMax = 3;

/// Whether an emoji-only message keeps its bubble behind the glyphs. On by
/// default, which is how they have always been drawn.
final emojiOnlyBubbleProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  return storesOrNull(
        ref,
      )?.settings.getBool(WeftSettings.emojiOnlyBubble, fallback: true) ??
      true;
});

/// How many emoji [text] is made of, or 0 when it holds anything else — a
/// letter, a digit, punctuation — or more than [max] of them.
///
/// Counted in grapheme clusters, so a family joined with zero-width joiners,
/// a flag or a skin-toned hand is one emoji, as the reader sees it. Spaces
/// between them are allowed and not counted.
int emojiOnlyCount(String text, {int max = kEmojiOnlyMax}) {
  var count = 0;
  for (final grapheme in text.characters) {
    if (grapheme.trim().isEmpty) continue;
    if (!_isEmoji(grapheme)) return 0;
    if (++count > max) return 0;
  }
  return count;
}

bool _isEmoji(String grapheme) {
  if (_typographic.contains(grapheme)) return false;
  return _emoji.hasMatch(grapheme);
}

/// A pictograph, a flag's regional indicator, or a keycap. `#`, `*` and the
/// digits are not emoji on their own, only with the enclosing keycap.
final RegExp _emoji = RegExp(
  // The analyzer does not know the binary property; the VM and dart2js do.
  // ignore: valid_regexps
  r'\p{Extended_Pictographic}|[\u{1F1E6}-\u{1F1FF}]|\u20E3',
  unicode: true,
);

/// Pictographic by Unicode's reckoning, but in text they are marks — © in a
/// footer, ™ after a name — and drawn alone they would be blown up to the
/// size of a sticker. With U+FE0F they ask for emoji presentation and count.
const Set<String> _typographic = {
  '©', // ©
  '®', // ®
  '‼', // ‼
  '⁉', // ⁉
  '™', // ™
  'ℹ', // ℹ
};
