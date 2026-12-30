import 'package:weft_richtext/weft_richtext.dart';

/// Whether [text] has a link or an e-mail address in it: anything a chat would
/// make tappable, except a phone number, and a few spellings more. Small
/// models repeat one that a message told them to, so what a model wrote is not
/// shown with it.
bool carriesAddress(String text) =>
    _address.hasMatch(text) ||
    linkifyPlainRun(
      text,
    ).any((span) => span is RichLink && !span.url.startsWith('tel:'));

final RegExp _address = RegExp(
  r'://|www\.|\S@\S|\b[\w-]+\.[a-z]{2,}/',
  caseSensitive: false,
);
