import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Turns a Tab typed into a text field into a move to the next field.
///
/// Tab moving focus is Flutter's default — `WidgetsApp` binds it to
/// [NextFocusIntent] — but only for a Tab that reaches the framework as a key
/// event. The iPhone build running on a Mac ("Designed for iPad") does not
/// always deliver it that way: UIKit hands the key to the focused text input
/// as text, the field receives a `\t` like any other character, and the
/// shortcut never hears of it. A single-line field keeps it, because the
/// single-line formatter only strips line breaks — so Tab in the username
/// field of the login screen typed a gap instead of reaching the password.
///
/// This formatter catches that edit: one `\t` replacing the selection, and
/// nothing else, is a Tab press. It is undone and focus moves on — back with
/// Shift held. Anything else containing a tab, a paste of tab-separated text
/// for instance, is left alone.
///
/// A Tab the framework did see as a key event has already moved focus, so if
/// one is still held the tab is only dropped, not acted on twice.
///
/// Give it to every text field, multi-line ones included: nowhere in the app
/// is a typed tab character the thing a user wants.
class TabMovesFocusFormatter extends TextInputFormatter {
  const TabMovesFocusFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (!newValue.text.contains('\t')) return newValue;
    final selection = oldValue.selection;
    if (!selection.isValid) return newValue;
    final typedTab =
        newValue.text ==
        oldValue.text.replaceRange(selection.start, selection.end, '\t');
    if (!typedTab) return newValue;

    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.logicalKeysPressed.contains(LogicalKeyboardKey.tab)) {
      final backwards = keyboard.isShiftPressed;
      final field = FocusManager.instance.primaryFocus;
      // Not from inside the edit: the field is still applying it, and losing
      // focus closes the connection the edit arrived on.
      scheduleMicrotask(() {
        if (field == null || !field.hasPrimaryFocus) return;
        backwards ? field.previousFocus() : field.nextFocus();
      });
    }
    return oldValue;
  }
}
