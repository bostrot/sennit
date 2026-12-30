import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../services/companion/companion_tools.dart';
import 'companion_tool_texts.dart';
import 'companion_tools_providers.dart';
import 'localisation.dart';
import 'show_more.dart';

/// How much the companion asks before it uses a tool, to pick one. The same
/// in the settings and in the sheet its chat opens.
///
/// The only place the mode is ever changed.
class CompanionModePicker extends ConsumerWidget {
  const CompanionModePicker({super.key, this.onPicked});

  /// Called once a mode was picked and, for the last one, confirmed.
  final VoidCallback? onPicked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final mode = ref.watch(companionToolSettingsProvider.select((s) => s.mode));

    Future<void> pick(CompanionToolMode? picked) async {
      if (picked == null) return;
      if (picked == CompanionToolMode.yolo &&
          mode != CompanionToolMode.yolo &&
          !await _confirmYolo(context)) {
        return;
      }
      if (!context.mounted) return;
      changeCompanionTools(ref, (s) => s.copyWith(mode: picked));
      onPicked?.call();
    }

    return RadioGroup<CompanionToolMode>(
      groupValue: mode,
      onChanged: (picked) => unawaited(pick(picked)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final m in CompanionToolMode.values) ...[
            RadioListTile<CompanionToolMode>(
              key: ValueKey('companion-mode-${m.id}'),
              value: m,
              title: Text(companionModeLabel(l10n, m)),
              subtitle: Text(companionModeBody(l10n, m)),
              secondary: Icon(
                companionModeIcon(m),
                color: m == CompanionToolMode.yolo
                    ? context.colors.error
                    : null,
              ),
            ),
            if (m == CompanionToolMode.askActions)
              ShowMore(
                l10n.companionModeAskMore,
                about: companionModeLabel(l10n, m),
                start: ShowMore.besideRadio(context),
              ),
          ],
        ],
      ),
    );
  }
}

/// The same choice in a sheet, from the companion's chat and the MCP page.
Future<void> showCompanionModeSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
                child: Text(
                  context.l10n.companionModeTitle,
                  style: context.text.titleMedium,
                ),
              ),
              const SizedBox(height: WeftSpace.sm),
              CompanionModePicker(onPicked: () => Navigator.of(context).pop()),
              const SizedBox(height: WeftSpace.md),
            ],
          ),
        ),
      ),
    );

Future<bool> _confirmYolo(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) {
        final l10n = context.l10n;
        return AlertDialog(
          icon: Icon(Icons.warning_amber_rounded, color: context.colors.error),
          title: Text(l10n.companionYoloTitle),
          content: SingleChildScrollView(child: Text(l10n.companionYoloBody)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              key: const ValueKey('companion-yolo-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: context.colors.error,
                foregroundColor: context.colors.onError,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.companionYoloConfirm),
            ),
          ],
        );
      },
    ) ??
    false;
