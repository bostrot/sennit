/// Formatting that survives a copy and paste inside Sennit.
///
/// The clipboard gets the plain words, as it always has: a message pasted
/// into a mail or a note must read "meet at six", not `meet at **six**`. What
/// Sennit copied is remembered beside it, so when exactly those words are
/// pasted back into the composer — which writes markdown — the bold, links,
/// spoilers and mentions come back with them.
library;

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

({String plain, String markdown})? _copied;

/// Notes that [plain] went onto the clipboard from a message whose
/// formatting reads as [markdown]. Null, or the same words, forgets it.
void rememberCopiedFormatting(String plain, String? markdown) {
  _copied = markdown == null || markdown == plain
      ? null
      : (plain: plain, markdown: markdown);
}

/// The markdown to paste in place of [pasted], when it is what Sennit last
/// copied and nobody has copied anything else since.
String? copiedFormattingFor(String? pasted) {
  final copied = _copied;
  if (copied == null || pasted == null) return null;
  return pasted == copied.plain ? copied.markdown : null;
}

/// Pastes the clipboard into [value] with its remembered formatting, handing
/// the result to [apply]. False when there is none to restore, so the caller
/// pastes the ordinary way.
Future<bool> pasteCopiedFormatting(
  TextEditingValue value,
  void Function(TextEditingValue value) apply,
) async {
  if (_copied == null) return false;
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  final markdown = copiedFormattingFor(data?.text);
  if (markdown == null) return false;
  final selection = value.selection.isValid
      ? value.selection
      : TextSelection.collapsed(offset: value.text.length);
  final text = value.text.replaceRange(
    selection.start,
    selection.end,
    markdown,
  );
  apply(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: selection.start + markdown.length,
      ),
    ),
  );
  return true;
}

@visibleForTesting
void resetCopiedFormatting() => _copied = null;
