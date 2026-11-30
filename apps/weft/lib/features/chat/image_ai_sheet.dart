import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:weft_attachments/weft_attachments.dart' show ShrinkPlan;
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart' show shrinkImage;

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../services/ai/describe_image.dart';

/// How a picture is sized before it is sent to the vision model: big enough
/// to read a receipt, small enough to be quick. Re-encoding also drops the
/// photo's metadata — where it was taken included — and turns a format the
/// model does not read (HEIC, WebP) into JPEG.
const ShrinkPlan kImageAiPlan = ShrinkPlan(
  longestEdge: 1568,
  jpegQuality: 85,
  maxBytes: 1500000,
);

/// Asks the vision model about the picture in [file] and shows the answer.
///
/// [ask] is given the picture, already shrunk, and returns the model's text
/// or null. The answer is labelled as written by AI.
Future<void> showImageAiSheet(
  BuildContext context, {
  required File file,
  required ImageTask task,
  required Future<String?> Function(Uint8List bytes, String mimeType) ask,
}) {
  return showWeftPanel<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _ImageAiSheet(file: file, task: task, ask: ask),
  );
}

class _ImageAiSheet extends StatefulWidget {
  const _ImageAiSheet({
    required this.file,
    required this.task,
    required this.ask,
  });

  final File file;
  final ImageTask task;
  final Future<String?> Function(Uint8List bytes, String mimeType) ask;

  @override
  State<_ImageAiSheet> createState() => _ImageAiSheetState();
}

class _ImageAiSheetState extends State<_ImageAiSheet> {
  bool _working = true;
  String? _answer;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _working = true;
      _answer = null;
    });
    String? answer;
    try {
      final shrunk = await shrinkImage(
        await widget.file.readAsBytes(),
        kImageAiPlan,
      );
      if (shrunk != null) {
        answer = await widget.ask(shrunk.bytes, shrunk.mimeType);
      }
    } on Object catch (error) {
      debugPrint('weft: image ai: $error');
    }
    if (!mounted) return;
    setState(() {
      _working = false;
      _answer = answer;
    });
    if (answer != null) announce(context, answer);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final answer = _answer;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.lg,
          0,
          WeftSpace.lg,
          WeftSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.task == ImageTask.describe
                  ? l10n.imageAiDescribeTitle
                  : l10n.imageAiReadTextTitle,
              style: context.text.titleMedium,
            ),
            const SizedBox(height: WeftSpace.md),
            if (_working)
              Row(
                children: [
                  const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: WeftSpace.md),
                  Expanded(child: Text(l10n.imageAiWorking)),
                ],
              )
            else if (answer == null) ...[
              Text(l10n.imageAiNoAnswer),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _run,
                  child: Text(l10n.proTryAgain),
                ),
              ),
            ] else ...[
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.5,
                ),
                child: SingleChildScrollView(child: SelectableText(answer)),
              ),
              const SizedBox(height: WeftSpace.sm),
              // EU AI Act Art. 50: say that a machine wrote it.
              Text(l10n.imageAiLabel, style: context.text.bodySmall),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  icon: const Icon(Icons.copy_rounded),
                  label: Text(l10n.commonCopy),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: answer));
                    if (context.mounted) {
                      showWeftMessage(context, l10n.chatCopiedToClipboard);
                    }
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
