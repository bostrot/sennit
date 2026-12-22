/// Formatting in the composer: bold, italic, strikethrough, code and spoiler.
///
/// The composer is a plain text field and a message goes out as the markdown
/// typed into it, rendered by the SDK. So formatting here is nothing more than
/// putting the markers that markdown already understands around the selected
/// words — `**bold**`, `*italic*`, `~~struck~~`, `` `code` `` and the SDK's
/// `||spoiler||` — which keeps what is sent identical to what someone typing
/// the markers by hand would send, and keeps the draft editable as text.
///
/// Offered three ways: the text selection toolbar on a phone, the right-click
/// menu on a desktop, and the usual keys (`composerFormatShortcuts`).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:weft_richtext/weft_richtext.dart' show escapeSpoilerText;

import '../../app/localisation.dart';
import 'copied_formatting.dart';

/// One of the composer's formats.
enum ComposerFormat {
  bold('**'),
  italic('*'),
  strikethrough('~~'),
  code('`'),
  spoiler('||');

  const ComposerFormat(this.marker);

  /// The markdown that goes on both sides of the formatted text.
  final String marker;

  /// The menu item's and the shortcut sheet's name for it.
  String label(AppL10n l10n) => switch (this) {
    bold => l10n.composerFormatBold,
    italic => l10n.composerFormatItalic,
    strikethrough => l10n.composerFormatStrikethrough,
    code => l10n.composerFormatCode,
    spoiler => l10n.composerFormatSpoiler,
  };

  /// The letter of its shortcut, with ⌘ on Apple platforms and Ctrl elsewhere.
  LogicalKeyboardKey get key => switch (this) {
    bold => LogicalKeyboardKey.keyB,
    italic => LogicalKeyboardKey.keyI,
    strikethrough => LogicalKeyboardKey.keyX,
    code => LogicalKeyboardKey.keyE,
    spoiler => LogicalKeyboardKey.keyH,
  };

  /// Whether the shortcut takes Shift as well: ⌘B, ⌘I and ⌘E are the editors'
  /// own, ⇧⌘X is strikethrough where the team messengers have one, and ⇧⌘H —
  /// "hide" — is free in every app Sennit sits next to.
  bool get shift => this == strikethrough || this == spoiler;
}

/// [value] with [format] applied to its selection.
///
/// * A selection already wrapped in the format's markers — inside or just
///   outside them — is unwrapped, so the same command toggles.
/// * Whitespace at either end of the selection stays outside the markers:
///   markdown does not read `** bold**` as bold.
/// * A selection over several lines is formatted line by line, because an
///   inline marker does not carry across a paragraph.
/// * With nothing selected, the pair of markers goes in at the caret, and the
///   caret between them, ready for the words.
///
/// A spoiler's bars are escaped inside it, or the SDK would read the words
/// before the first bar as the spoiler's reason. Code takes a double backtick
/// when the selection has one of its own.
TextEditingValue applyComposerFormat(
  TextEditingValue value,
  ComposerFormat format,
) {
  final text = value.text;
  final selection = value.selection;
  if (!selection.isValid) return value;
  var start = selection.start;
  var end = selection.end;

  if (start == end) {
    final marker = format.marker;
    return TextEditingValue(
      text: text.replaceRange(start, end, '$marker$marker'),
      selection: TextSelection.collapsed(offset: start + marker.length),
    );
  }

  // Ends trimmed of whitespace; a selection of nothing but whitespace is
  // left alone.
  while (start < end && _isSpace(text[start])) {
    start++;
  }
  while (end > start && _isSpace(text[end - 1])) {
    end--;
  }
  if (start == end) return value;

  final unwrapped = _unwrap(text, start, end, format);
  if (unwrapped != null) return unwrapped;

  final selected = text.substring(start, end);
  if (selected.contains('\n')) {
    final lines = selected.split('\n');
    final formatted = lines
        .map((line) {
          final trimmed = line.trim();
          if (trimmed.isEmpty) return line;
          final at = line.indexOf(trimmed);
          return line.substring(0, at) +
              _wrap(trimmed, format) +
              line.substring(at + trimmed.length);
        })
        .join('\n');
    return TextEditingValue(
      text: text.replaceRange(start, end, formatted),
      selection: TextSelection(
        baseOffset: start,
        extentOffset: start + formatted.length,
      ),
    );
  }

  final (open, inner, close) = _wrapParts(selected, format);
  return TextEditingValue(
    text: text.replaceRange(start, end, '$open$inner$close'),
    // The words stay selected, inside the markers, so a second format can be
    // added straight away and the same one can be taken off again.
    selection: TextSelection(
      baseOffset: start + open.length,
      extentOffset: start + open.length + inner.length,
    ),
  );
}

String _wrap(String text, ComposerFormat format) {
  final (open, inner, close) = _wrapParts(text, format);
  return '$open$inner$close';
}

(String, String, String) _wrapParts(String text, ComposerFormat format) {
  switch (format) {
    case ComposerFormat.spoiler:
      return ('||', escapeSpoilerText(text), '||');
    case ComposerFormat.code when text.contains('`'):
      // A backtick inside needs a longer fence, and a space between it and a
      // fence keeps the two apart.
      return ('`` ', text, ' ``');
    case _:
      return (format.marker, text, format.marker);
  }
}

/// [text] with [format]'s markers taken off the words between [start] and
/// [end], or null when they are not wrapped in them.
TextEditingValue? _unwrap(
  String text,
  int start,
  int end,
  ComposerFormat format,
) {
  final marker = format.marker;
  final m = marker.length;
  final selected = text.substring(start, end);

  // The markers selected along with the words, or just outside them.
  final (int, int)? outer =
      selected.length > 2 * m &&
          selected.startsWith(marker) &&
          selected.endsWith(marker) &&
          !_longerRun(text, start, end, format)
      ? (start, end)
      : start >= m &&
            end + m <= text.length &&
            text.substring(start - m, start) == marker &&
            text.substring(end, end + m) == marker &&
            !_longerRun(text, start - m, end + m, format)
      ? (start - m, end + m)
      : null;
  if (outer == null) return null;
  final (from, to) = outer;
  var inner = text.substring(from + m, to - m);
  if (format == ComposerFormat.spoiler) inner = inner.replaceAll(r'\|', '|');
  return TextEditingValue(
    text: text.replaceRange(from, to, inner),
    selection: TextSelection(
      baseOffset: from,
      extentOffset: from + inner.length,
    ),
  );
}

/// Whether the markers at [start] and [end] are part of a longer run —
/// italic's `*` that is really one half of bold's `**` — and so belong to a
/// different format.
bool _longerRun(String text, int start, int end, ComposerFormat format) {
  if (format != ComposerFormat.italic) return false;
  final before = start > 0 && text[start - 1] == '*';
  final after = end < text.length && text[end] == '*';
  final innerOpen = start + 1 < text.length && text[start + 1] == '*';
  final innerClose = end - 2 >= 0 && text[end - 2] == '*';
  return (before && after) || (innerOpen && innerClose);
}

bool _isSpace(String char) => char.trim().isEmpty;

/// The composer's selection toolbar and right-click menu: the platform's own
/// items — cut, copy, paste, select all — then the formats, while some text
/// is selected.
///
/// A top-level function, passed as a tear-off, on purpose. [EditableText]
/// compares its `contextMenuBuilder` by identity, and a new closure — which a
/// lambda written in a `build` method is, every time — makes it throw away its
/// selection overlay and build another. The composer is rebuilt on every
/// change to its controller, a moved selection included, so on a phone the
/// handles were torn down under the finger mid-drag: they went missing,
/// lagged a line behind the highlight, or moved a selection the user was no
/// longer dragging.
Widget composerContextMenu(BuildContext context, EditableTextState state) {
  final l10n = context.l10n;
  final hasSelection = !state.textEditingValue.selection.isCollapsed;
  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: state.contextMenuAnchors,
    buttonItems: [
      for (final item in state.contextMenuButtonItems)
        item.type == ContextMenuButtonType.paste
            ? item.copyWith(onPressed: () => _paste(state, item.onPressed))
            : item,
      if (hasSelection)
        for (final format in ComposerFormat.values)
          ContextMenuButtonItem(
            label: format.label(l10n),
            onPressed: () {
              state.hideToolbar();
              final controller = state.widget.controller;
              controller.value = applyComposerFormat(controller.value, format);
            },
          ),
    ],
  );
}

/// Paste, with a message copied in Sennit coming back formatted; anything
/// else is the platform's own paste.
Future<void> _paste(EditableTextState state, VoidCallback? fallback) async {
  final value = state.textEditingValue;
  state.hideToolbar();
  final restored = await pasteCopiedFormatting(
    value,
    (next) =>
        state.userUpdateTextEditingValue(next, SelectionChangedCause.toolbar),
  );
  if (!restored && state.mounted) fallback?.call();
}
