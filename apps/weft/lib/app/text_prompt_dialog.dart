import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import 'localisation.dart';
import 'secret_on_screen.dart';

/// A dialog that asks for one line of text and pops it, or pops null.
///
/// Stateful, and owning its controller, because the alternative — building the
/// controller at the call site and disposing it when `showDialog` returns —
/// disposes it while the dialog's exit animation is still rebuilding the field
/// it belongs to. That is a "used after being disposed" assertion in the frame
/// after every dialog, which is exactly what this replaced.
///
/// Shared rather than private to the devices screen, which is where the bug was
/// found and fixed: a second copy would be a second chance to reintroduce it.
class TextPromptDialog extends StatefulWidget {
  const TextPromptDialog({
    super.key,
    required this.title,
    required this.message,
    required this.fieldLabel,
    required this.confirmLabel,
    this.initialValue = '',
    this.obscure = false,
    this.secret = false,
    this.helperText,
  });

  final String title;
  final String message;
  final String fieldLabel;
  final String confirmLabel;
  final String initialValue;
  final bool obscure;

  /// What is typed is a password, though shown. [obscure] says so too.
  final bool secret;

  /// The line under the field, for the case where what to type is not obvious
  /// from its label — an optional passphrase, say.
  final String? helperText;

  @override
  State<TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<TextPromptDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SecretOnScreen(
      secret: widget.obscure || widget.secret,
      child: AlertDialog(
        title: Text(widget.title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.message),
            const SizedBox(height: WeftSpace.md),
            TextField(
              controller: _controller,
              inputFormatters: const [TabMovesFocusFormatter()],
              autofocus: true,
              obscureText: widget.obscure,
              decoration: InputDecoration(
                labelText: widget.fieldLabel,
                helperText: widget.helperText,
                helperMaxLines: 3,
              ),
              onSubmitted: (value) => Navigator.of(context).pop(value),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_controller.text),
            child: Text(widget.confirmLabel),
          ),
        ],
      ),
    );
  }
}
