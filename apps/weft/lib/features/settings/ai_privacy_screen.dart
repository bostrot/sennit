import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/ai_sources.dart';
import '../../app/billing_providers.dart';
import '../../app/localisation.dart';
import '../../app/show_more.dart';
import '../../app/search_by_meaning.dart';
import '../../app/stores.dart';
import 'ai_advanced_screen.dart' show aiSourceLabel;
import 'person_memory_settings_screen.dart';
import 'settings_section.dart' show SettingsList;

/// What the AI sends where, in one place: which source each feature uses
/// now, what each source does with what it is sent, and the rule for
/// encrypted chats.
class AiPrivacyScreen extends ConsumerWidget {
  const AiPrivacyScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    ref.watch(settingsRevisionProvider);
    final settings = ref.watch(storesProvider).settings;
    final sennitAiEnabled = ref.watch(sennitAiEnabledProvider);

    final inUse = [
      (
        l10n.aiCapabilityChat,
        chatSourceOf(settings, sennitAiEnabled: sennitAiEnabled),
      ),
      (
        l10n.aiCapabilitySearch,
        aiEffectiveSourceOf(
          settings,
          AiCapability.search,
          sennitAiEnabled: sennitAiEnabled,
        ),
      ),
      (
        l10n.aiCapabilityVoice,
        aiEffectiveSourceOf(
          settings,
          AiCapability.voice,
          sennitAiEnabled: sennitAiEnabled,
        ),
      ),
    ];

    Widget explained(IconData icon, String title, String body) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(body),
    );

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.aiPrivacyTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            _Heading(l10n.aiPrivacyInUse),
            for (final (feature, source) in inUse)
              MergeSemantics(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: WeftSpace.xs),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(feature, style: context.text.bodyMedium),
                      ),
                      Text(
                        aiSourceLabel(l10n, source),
                        style: context.text.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: WeftSpace.lg),
            _Heading(l10n.aiPrivacyWhereTitle),
            if (sennitAiEnabled) ...[
              explained(
                Icons.cloud_outlined,
                l10n.endpointsLlmProviderSennitAi,
                l10n.aiPrivacySennitAi,
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: () => _open(SennitAi.privacy),
                  child: Text(l10n.sennitAiPrivacyLink),
                ),
              ),
            ],
            explained(
              Icons.smartphone_rounded,
              l10n.endpointsLlmProviderOnDevice,
              l10n.aiPrivacyOnDevice,
            ),
            explained(
              Icons.dns_outlined,
              l10n.aiSourceServerTitle,
              l10n.aiPrivacyServer,
            ),
            const SizedBox(height: WeftSpace.lg),
            _Heading(l10n.aiPrivacyImagesTitle),
            ShortText(
              l10n.aiPrivacyImages,
              more: l10n.aiPrivacyImagesMore,
              style: context.text.bodyMedium,
            ),
            SwitchListTile(
              key: const ValueKey('ai-read-images'),
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.aiReadImagesTitle),
              subtitle: Text(l10n.aiReadImagesSubtitle),
              value: settings.getBool(
                WeftSettings.aiReadImages,
                fallback: true,
              ),
              onChanged: (value) {
                settings.setBool(WeftSettings.aiReadImages, value: value);
                ref.read(settingsRevisionProvider.notifier).bump();
              },
            ),
            const SizedBox(height: WeftSpace.lg),
            _Heading(l10n.aiPrivacyEncryptedTitle),
            ShortText(
              l10n.aiPrivacyEncrypted,
              more: l10n.aiPrivacyEncryptedMore,
              style: context.text.bodyMedium,
              below: WeftSpace.sm,
            ),
            const SearchByMeaningTile(),
            ListTile(
              key: const ValueKey('ai-privacy-memory'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.sticky_note_2_outlined),
              title: Text(l10n.personMemoryEncryptedTitle),
              subtitle: Text(l10n.personMemoryEncryptedSubtitle),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const PersonMemorySettingsScreen(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Future<void> _open(Uri uri) async {
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object catch (error) {
      debugPrint('weft: could not open $uri: $error');
    }
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: WeftSpace.sm),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
      ),
    ),
  );
}
