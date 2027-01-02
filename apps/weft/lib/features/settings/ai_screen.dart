import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/advanced_settings.dart';
import '../../app/ai_features.dart';
import '../../app/ai_sources.dart';
import '../../app/billing_providers.dart';
import '../../app/llm_settings.dart';
import '../../app/localisation.dart';
import '../../app/search_by_meaning.dart';
import '../../app/sennit_ai_search.dart';
import '../../app/stores.dart';
import '../../services/ai/on_device/on_device_models.dart';
import 'ai_advanced_screen.dart';
import 'ai_changes_screen.dart';
import 'ai_features_screen.dart';
import 'ai_privacy_screen.dart';
import 'auto_reply_screen.dart';
import 'endpoints_screen.dart';
import 'models_screen.dart';
import 'pro_screen.dart' show SennitAiUsageLine, pushProScreen;
import 'sennit_ai_free_sheet.dart';
import 'settings_section.dart';

/// Every AI setting behind one door, starting with the one question most
/// people have: where does it run?
///
/// Three cards answer it — Sennit AI, this device, the user's own server —
/// and the answer applies to every AI feature. What used to sit beside it
/// is a step further in: single features set apart under Advanced, the
/// features themselves, and what is sent where. Downloading a model is not
/// part of the choice: the device card leads to the models, and so does
/// Advanced, because a search model can stay on the device whatever answers
/// the chats.
class AiSettingsScreen extends ConsumerWidget {
  const AiSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    ref.watch(settingsRevisionProvider);
    final stores = ref.watch(storesProvider);
    final settings = stores.settings;
    final sennitAiEnabled = ref.watch(sennitAiEnabledProvider);
    final main = aiMainSourceOf(settings, sennitAiEnabled: sennitAiEnabled);
    final abilities = ref.watch(aiAbilitiesProvider);

    // Sennit AI just picked, or subscribed to from here: the one question it
    // comes with, asked once where it was turned on.
    ref.listen(searchByMeaningAsksProvider, (before, asks) {
      if (asks && before == false) unawaited(askSearchByMeaning(context));
    });

    void push(Widget screen) => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));

    void choose(AiSource source) {
      if (source != main || !aiMainSourceChosen(settings)) {
        changeAiSources(stores, (s) => setAiMainSource(s, source));
        ref.read(settingsRevisionProvider.notifier).bump();
      }
      // Picked but not usable yet: straight to where it is set up. Sennit AI
      // without a subscription asks first whether to turn on its free
      // requests; until the user says yes, nothing is sent.
      if (source == AiSource.sennitAi &&
          !ref.read(proControllerProvider).subscribed() &&
          !sennitAiFreeOn(settings)) {
        unawaited(offerSennitAiFree(context, ref));
      } else if (source == AiSource.onDevice &&
          onDeviceLlmModelOf(settings) == null) {
        push(const ModelsScreen());
      } else if (source == AiSource.server &&
          (settings.getString(WeftSettings.llmBaseUrl) ?? '').trim().isEmpty) {
        push(const EndpointsScreen());
      }
    }

    Widget tile({
      required Key key,
      required IconData icon,
      required String title,
      required String subtitle,
      required Widget screen,
    }) {
      return ListTile(
        key: key,
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => push(screen),
      );
    }

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.settingsAiTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.only(bottom: WeftSpace.xxl),
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.lg,
                WeftSpace.lg,
                WeftSpace.xs,
              ),
              child: Semantics(
                header: true,
                child: Text(l10n.aiWhereTitle, style: context.text.titleMedium),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                0,
                WeftSpace.lg,
                WeftSpace.md,
              ),
              child: Text(
                l10n.aiWhereSubtitle,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
            if (sennitAiEnabled)
              AiSourceCard(
                key: const ValueKey('ai-source-sennit_ai'),
                icon: Icons.cloud_outlined,
                title: l10n.endpointsLlmProviderSennitAi,
                body: l10n.aiSourceSennitAiBody,
                selected: main == AiSource.sennitAi,
                onSelect: () => choose(AiSource.sennitAi),
                status: const _SennitAiStatus(),
              ),
            if (onDeviceLlmSupported)
              AiSourceCard(
                key: const ValueKey('ai-source-on_device'),
                icon: Icons.smartphone_rounded,
                title: l10n.endpointsLlmProviderOnDevice,
                body: l10n.aiSourceOnDeviceBody,
                selected: main == AiSource.onDevice,
                onSelect: () => choose(AiSource.onDevice),
                status: _StatusLine(_onDeviceStatus(context, settings)),
                action: TextButton(
                  key: const ValueKey('ai-manage-models'),
                  onPressed: () => push(const ModelsScreen()),
                  child: Text(l10n.aiManageModels),
                ),
              ),
            AiSourceCard(
              key: const ValueKey('ai-source-server'),
              icon: Icons.dns_outlined,
              title: l10n.aiSourceServerTitle,
              body: l10n.aiSourceServerBody,
              selected: main == AiSource.server,
              onSelect: () => choose(AiSource.server),
              status: _StatusLine(_serverStatus(context, settings)),
              action: TextButton(
                key: const ValueKey('ai-set-up-server'),
                onPressed: () => push(const EndpointsScreen()),
                child: Text(l10n.aiSetUpServer),
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            const Divider(height: 1),
            const SearchByMeaningTile(),
            tile(
              key: const ValueKey('ai-features'),
              icon: Icons.auto_awesome_outlined,
              title: l10n.aiFeaturesTitle,
              subtitle: l10n.aiFeaturesCount(
                aiFeaturesOn(settings, abilities),
                AiFeatureSwitch.values.length,
              ),
              screen: const AiFeaturesScreen(),
            ),
            tile(
              key: const ValueKey('ai-privacy'),
              icon: Icons.shield_outlined,
              title: l10n.aiPrivacyTitle,
              subtitle: l10n.aiPrivacySubtitle,
              screen: const AiPrivacyScreen(),
            ),
            tile(
              key: const ValueKey('ai-changes'),
              icon: Icons.history_rounded,
              title: l10n.aiSettingHistoryTitle,
              subtitle: l10n.aiSettingHistorySubtitle,
              screen: const AiChangesScreen(),
            ),
            SettingsAdvanced(
              area: AdvancedArea.ai,
              summary: l10n.settingsAdvancedAiSummary,
              children: [
                tile(
                  key: const ValueKey('ai-advanced'),
                  icon: Icons.call_split_rounded,
                  title: l10n.aiSplitTitle,
                  subtitle: l10n.aiAdvancedSubtitle,
                  screen: const AiAdvancedScreen(),
                ),
                tile(
                  key: const ValueKey('ai-auto-reply'),
                  icon: Icons.smart_toy_outlined,
                  title: l10n.settingsAutoReplyTitle,
                  subtitle: l10n.settingsAutoReplySubtitle,
                  screen: const AutoReplyScreen(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _onDeviceStatus(BuildContext context, SettingsStore settings) {
    final model = onDeviceLlmModelOf(settings);
    if (model == null) return context.l10n.aiSourceNoModel;
    return context.l10n.aiSourceModelStatus(
      model.model.displayName,
      modelSizeLabel(model.model.totalBytes),
    );
  }

  static String _serverStatus(BuildContext context, SettingsStore settings) {
    final url = (settings.getString(WeftSettings.llmBaseUrl) ?? '').trim();
    final host = Uri.tryParse(url)?.host ?? '';
    return host.isEmpty
        ? context.l10n.aiSourceServerNotSet
        : context.l10n.aiSourceServerStatus(host);
  }
}

/// How many AI features are on and can run.
int aiFeaturesOn(SettingsStore settings, AiAbilities abilities) => [
  for (final f in AiFeatureSwitch.values)
    if (abilities.canRun(f.need) && aiFeatureOn(settings, f, abilities)) f,
].length;

/// Where the AI runs and how much of it is on, for the settings start page.
/// Null while no AI is set up.
String? aiSettingsSummary(BuildContext context, WidgetRef ref) {
  ref.watch(settingsRevisionProvider);
  final SettingsStore settings;
  try {
    settings = ref.watch(storesProvider).settings;
  } on Object {
    return null;
  }
  final abilities = ref.watch(aiAbilitiesProvider);
  if (!abilities.chat) return null;
  final source = aiMainSourceOf(
    settings,
    sennitAiEnabled: ref.watch(sennitAiEnabledProvider),
  );
  return context.l10n.settingsAiSummary(
    aiSourceLabel(context.l10n, source),
    aiFeaturesOn(settings, abilities),
  );
}

/// One answer to "where should Sennit's AI run?": a card read and picked as
/// a radio button, with its status, and a way to set it up beside it.
class AiSourceCard extends StatelessWidget {
  const AiSourceCard({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.selected,
    required this.onSelect,
    required this.status,
    this.action,
  });

  final IconData icon;
  final String title;
  final String body;
  final bool selected;
  final VoidCallback onSelect;
  final Widget status;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        0,
        WeftSpace.lg,
        WeftSpace.md,
      ),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: selected ? colors.primary : colors.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The card is the radio button: one tap target, read as "Sennit
            // AI, selected, 1 of 3" rather than as an icon, a title and a
            // paragraph.
            Semantics(
              inMutuallyExclusiveGroup: true,
              checked: selected,
              button: true,
              child: InkWell(
                onTap: onSelect,
                child: Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    WeftSpace.lg,
                    WeftSpace.lg,
                    WeftSpace.lg,
                    action == null ? WeftSpace.lg : 0,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        icon,
                        size: 28,
                        color: selected ? colors.primary : null,
                      ),
                      const SizedBox(width: WeftSpace.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: context.text.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: WeftSpace.xs),
                            Text(body, style: context.text.bodySmall),
                            const SizedBox(height: WeftSpace.sm),
                            status,
                          ],
                        ),
                      ),
                      const SizedBox(width: WeftSpace.sm),
                      ExcludeSemantics(
                        child: Icon(
                          selected
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_unchecked_rounded,
                          color: selected
                              ? colors.primary
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (action != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: WeftSpace.lg + 28 + WeftSpace.md - WeftSpace.md,
                  bottom: WeftSpace.xs,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: action,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: context.text.labelMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    ),
  );
}

/// Sennit AI's status: subscribed, with this month's use; on free requests,
/// with what is left of them; or the ways to try it and to subscribe.
class _SennitAiStatus extends ConsumerWidget {
  const _SennitAiStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    if (ref.watch(proControllerProvider).subscribed()) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.check_circle_rounded,
                size: 16,
                color: context.palette.online,
              ),
              const SizedBox(width: WeftSpace.xs),
              Text(l10n.aiSourceActive, style: context.text.labelMedium),
            ],
          ),
          const SennitAiUsageLine(),
        ],
      );
    }
    final settings = ref.watch(storesProvider).settings;
    ref.watch(settingsRevisionProvider);
    if (sennitAiFreeOn(settings)) return const SennitAiFreeStatus();
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: WeftSpace.sm,
      children: [
        _StatusLine(l10n.aiSourceNotSubscribed),
        TextButton(
          key: const ValueKey('ai-try-free'),
          onPressed: () => unawaited(offerSennitAiFree(context, ref)),
          child: Text(l10n.sennitAiTryFree),
        ),
        TextButton(
          key: const ValueKey('ai-subscribe'),
          onPressed: () => pushProScreen(context),
          child: Text(l10n.sennitAiSubscribe),
        ),
      ],
    );
  }
}
