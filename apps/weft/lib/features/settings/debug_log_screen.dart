import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/billing_providers.dart';
import '../../app/localisation.dart';
import '../../app/show_more.dart';
import '../../services/diagnostics/debug_report.dart';

/// "Send debug log": what is in it, the log itself, and the share sheet.
///
/// Nothing is uploaded. The user reads what would go, then picks where it
/// goes — mail, a GitHub issue, a chat — through the system share sheet.
class DebugLogScreen extends ConsumerStatefulWidget {
  const DebugLogScreen({super.key, this.load});

  /// Builds the report; tests pass their own.
  final Future<String> Function()? load;

  @override
  ConsumerState<DebugLogScreen> createState() => _DebugLogScreenState();
}

class _DebugLogScreenState extends ConsumerState<DebugLogScreen> {
  Future<String>? _report;
  final _shareButton = GlobalKey();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _report ??=
        widget.load?.call() ??
        buildDebugReport(
          locale: Localizations.localeOf(context).toLanguageTag(),
          edition: ref.read(sennitEditionProvider),
        );
  }

  Future<void> _share(String report) async {
    final box = _shareButton.currentContext?.findRenderObject() as RenderBox?;
    final origin = box == null
        ? null
        : box.localToGlobal(Offset.zero) & box.size;
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final name =
        'sennit-debug-log-${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}.txt';
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(
            utf8.encode(report),
            mimeType: 'text/plain',
            name: name,
          ),
        ],
        fileNameOverrides: [name],
        subject: context.l10n.debugLogTitle,
        sharePositionOrigin: origin,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.settingsReportTitle)),
      body: WeftReadingPane(
        child: FutureBuilder<String>(
          future: _report,
          builder: (context, snapshot) {
            final report = snapshot.data;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    WeftSpace.lg,
                    WeftSpace.lg,
                    WeftSpace.lg,
                    WeftSpace.md,
                  ),
                  child: ShortText(
                    l10n.debugLogExplanation,
                    more: l10n.debugLogMore,
                    style: context.text.bodyMedium,
                  ),
                ),
                Expanded(
                  child: Container(
                    margin: const EdgeInsets.symmetric(
                      horizontal: WeftSpace.lg,
                    ),
                    decoration: BoxDecoration(
                      color: context.colors.surfaceContainerHighest,
                      borderRadius: WeftRadius.allMd,
                    ),
                    child: switch (snapshot) {
                      AsyncSnapshot(hasError: true) => Center(
                        child: Text(l10n.debugLogLoadFailed),
                      ),
                      AsyncSnapshot(:final data?) => Scrollbar(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(WeftSpace.md),
                          child: SelectableText(
                            data,
                            // Machine text, read left to right in every
                            // language.
                            textDirection: TextDirection.ltr,
                            style: context.text.bodySmall?.copyWith(
                              fontFamily: 'monospace',
                              fontFamilyFallback: const ['Menlo', 'Courier'],
                            ),
                          ),
                        ),
                      ),
                      _ => const Center(child: CircularProgressIndicator()),
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(WeftSpace.lg),
                  child: FilledButton.icon(
                    key: _shareButton,
                    onPressed: report == null
                        ? null
                        : () => unawaited(_share(report)),
                    icon: const Icon(Icons.ios_share_rounded),
                    label: Text(l10n.debugLogShare),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
