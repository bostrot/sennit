import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/ai_settings/setting_card.dart';
import '../../app/ai_settings/setting_changes.dart';
import '../../app/localisation.dart';

/// "Changed by AI": every setting the assistant or a program changed on this
/// device, when, by whom, and the way back.
class AiChangesScreen extends ConsumerWidget {
  const AiChangesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final changes = ref.watch(settingHistoryProvider);
    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.aiSettingHistoryTitle)),
      body: changes.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(WeftSpace.xl),
                child: Text(
                  l10n.aiSettingHistoryEmpty,
                  textAlign: TextAlign.center,
                  style: context.text.bodyLarge?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
            )
          : WeftReadingPane(
              child: ListView.separated(
                padding:
                    const EdgeInsets.all(WeftSpace.lg) +
                    EdgeInsets.only(
                      bottom: MediaQuery.paddingOf(context).bottom,
                    ),
                itemCount: changes.length,
                separatorBuilder: (_, _) => const Divider(height: WeftSpace.xl),
                itemBuilder: (context, i) {
                  final change = changes[i];
                  return Row(
                    key: ValueKey('ai-change-${change.id}'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        change.client == null
                            ? Icons.auto_awesome_outlined
                            : Icons.terminal_rounded,
                        color: context.colors.primary,
                      ),
                      const SizedBox(width: WeftSpace.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              change.client == null
                                  ? l10n.companionTitle
                                  : l10n.aiSettingByProgram(change.client!),
                              style: context.text.labelMedium?.copyWith(
                                color: context.colors.onSurfaceVariant,
                              ),
                            ),
                            SettingChangeView(change: change),
                          ],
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
