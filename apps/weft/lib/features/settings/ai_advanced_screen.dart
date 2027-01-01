import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;
import 'package:weft_store/weft_store.dart';

import '../../app/ai_sources.dart';
import '../../app/billing_providers.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart' show chatRepositoryProvider;
import '../../app/search_by_meaning.dart';
import '../../app/stores.dart';
import '../../app/transcription_service.dart';
import '../../services/ai/on_device/on_device_models.dart';
import '../../services/transcription/transcription_languages.dart';
import 'endpoints_screen.dart';
import 'models_screen.dart';
import 'pro_screen.dart' show pushProScreen;
import 'settings_section.dart';

/// The AI's single features set apart from the main choice: replies, search
/// and voice messages, each on a source of its own.
///
/// Most people never come here. It is for the mix that makes sense —
/// Sennit AI writing the replies while search stays on the device — and for
/// the voice messages' language, which every source reads. Saves as it goes.
class AiAdvancedScreen extends ConsumerWidget {
  const AiAdvancedScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    ref.watch(settingsRevisionProvider);
    final stores = ref.watch(storesProvider);
    final settings = stores.settings;
    final sennitAiEnabled = ref.watch(sennitAiEnabledProvider);
    final main = aiMainSourceOf(settings, sennitAiEnabled: sennitAiEnabled);

    void push(Widget screen) => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));

    void set(AiCapability capability, AiSource? source) {
      changeAiSources(stores, (s) => setAiOverride(s, capability, source));
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    List<Widget> section(AiCapability capability) {
      final override = aiOverrideOf(
        settings,
        capability,
        sennitAiEnabled: sennitAiEnabled,
      );
      final chat = capability == AiCapability.chat;
      final sources = aiSourcesFor(
        capability,
        sennitAiEnabled: sennitAiEnabled,
        onDeviceChat: onDeviceLlmSupported,
      );
      // What "follow the main choice" comes to for this feature now.
      final followed = chat
          ? main
          : aiEffectiveSourceOf(
              settings,
              capability,
              sennitAiEnabled: sennitAiEnabled,
              automatic: true,
            );
      final (title, subtitle) = switch (capability) {
        AiCapability.chat => (
          l10n.aiCapabilityChat,
          l10n.aiCapabilityChatSubtitle,
        ),
        AiCapability.search => (
          l10n.aiCapabilitySearch,
          l10n.aiCapabilitySearchSubtitle,
        ),
        AiCapability.voice => (
          l10n.aiCapabilityVoice,
          l10n.aiCapabilityVoiceSubtitle,
        ),
      };
      // An explicit pick that has nothing to run on yet says so, with the
      // way to set it up.
      final missing = chat || override == null || override == AiSource.off
          ? null
          : aiSourceSetUp(settings, capability, override)
          ? null
          : override;
      return [
        SettingsSectionHeader(title: title, subtitle: subtitle),
        RadioGroup<AiSource?>(
          groupValue: override,
          onChanged: (source) => set(capability, source),
          child: Column(
            children: [
              RadioListTile<AiSource?>(
                key: ValueKey('ai-${capability.name}-default'),
                value: null,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  chat
                      ? l10n.aiFollowMain(aiSourceLabel(l10n, followed))
                      : l10n.aiAutomatic(aiSourceLabel(l10n, followed)),
                ),
              ),
              for (final source in sources)
                RadioListTile<AiSource?>(
                  key: ValueKey('ai-${capability.name}-${source.id}'),
                  value: source,
                  contentPadding: EdgeInsets.zero,
                  title: Text(aiSourceLabel(l10n, source)),
                ),
            ],
          ),
        ),
        if (missing == AiSource.onDevice)
          _Hint(
            text: l10n.aiNeedsModel,
            action: l10n.aiManageModels,
            onPressed: () => push(const ModelsScreen()),
          ),
        if (missing == AiSource.server)
          _Hint(
            text: l10n.aiNeedsServer,
            action: l10n.aiSetUpServer,
            onPressed: () => push(const EndpointsScreen()),
          ),
        if (missing == AiSource.sennitAi &&
            !ref.watch(proControllerProvider).subscribed())
          _Hint(
            text: l10n.aiSourceNotSubscribed,
            action: l10n.sennitAiSubscribe,
            onPressed: () => pushProScreen(context),
          ),
        if (capability == AiCapability.search) const SearchByMeaningTile(),
        if (!chat)
          ListTile(
            key: ValueKey('ai-${capability.name}-models'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.download_for_offline_outlined),
            title: Text(l10n.modelsTitle),
            subtitle: Text(l10n.aiModelsIndependent),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => push(const ModelsScreen()),
          ),
        const SizedBox(height: WeftSpace.lg),
      ];
    }

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.aiAdvancedTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            Text(
              l10n.aiAdvancedIntro,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: WeftSpace.lg),
            ...section(AiCapability.chat),
            ...section(AiCapability.search),
            ...section(AiCapability.voice),
            _LanguageField(settings: settings),
            const SizedBox(height: WeftSpace.md),
            _VoiceOptions(settings: settings),
          ],
        ),
      ),
    );
  }
}

/// What [source] is called wherever a source is named.
String aiSourceLabel(AppL10n l10n, AiSource source) => switch (source) {
  AiSource.sennitAi => l10n.endpointsLlmProviderSennitAi,
  AiSource.onDevice => l10n.endpointsLlmProviderOnDevice,
  AiSource.server => l10n.aiSourceServerTitle,
  AiSource.off => l10n.aiSourceOff,
};

class _Hint extends StatelessWidget {
  const _Hint({
    required this.text,
    required this.action,
    required this.onPressed,
  });

  final String text;
  final String action;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: WeftSpace.sm),
    child: Row(
      children: [
        Icon(Icons.info_outline_rounded, size: 18, color: context.colors.error),
        const SizedBox(width: WeftSpace.sm),
        Expanded(child: Text(text, style: context.text.bodySmall)),
        TextButton(onPressed: onPressed, child: Text(action)),
      ],
    ),
  );
}

/// The spoken language sent with every voice message, whichever source
/// transcribes it.
///
/// Whisper detects it, so "detect" is the default; Cohere Transcribe cannot,
/// and an endpoint serving it reads no language as English — German speech
/// then comes back as an English rendering of what was said.
class _LanguageField extends ConsumerWidget {
  const _LanguageField({required this.settings});

  final SettingsStore settings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    // Empty for "detect it": the dropdown needs a non-null value to select.
    final language =
        settings.getString(WeftSettings.transcriptionLanguage) ?? '';
    return DropdownButtonFormField<String>(
      key: const ValueKey('transcription-language'),
      initialValue: language,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: l10n.endpointsTranscriptionLanguageField,
        helperText: l10n.endpointsTranscriptionLanguageHelper,
        helperMaxLines: 4,
      ),
      items: [
        DropdownMenuItem(
          value: '',
          child: Text(l10n.endpointsTranscriptionLanguageDetect),
        ),
        // A stored code from before this list grew, or typed into the
        // settings database by hand, stays selectable rather than throwing.
        if (language.isNotEmpty &&
            !kTranscriptionLanguages.containsKey(language))
          DropdownMenuItem(value: language, child: Text(language)),
        for (final entry in kTranscriptionLanguages.entries)
          DropdownMenuItem(value: entry.key, child: Text(entry.value)),
      ],
      onChanged: (value) {
        if (value == null || value.isEmpty) {
          settings.remove(WeftSettings.transcriptionLanguage);
        } else {
          settings.setString(WeftSettings.transcriptionLanguage, value);
        }
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// When voice messages are transcribed, and which networks' never are.
///
/// Here rather than under the server's address: on-device Whisper transcribes
/// automatically too, and the switch used to be reachable only by turning the
/// server on.
class _VoiceOptions extends ConsumerWidget {
  const _VoiceOptions({required this.settings});

  final SettingsStore settings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    List<ChatNetwork> networks;
    try {
      networks = ref.watch(chatRepositoryProvider).availableNetworks;
    } on Object {
      // No session yet: there is nothing to keep apart.
      networks = const [];
    }
    final excluded = transcriptionExcludedNetworks(settings);
    void changed() => ref.read(settingsRevisionProvider.notifier).bump();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('transcription-auto'),
          title: Text(l10n.endpointsAutoTranscribeTitle),
          subtitle: Text(l10n.endpointsAutoTranscribeSubtitle),
          value: settings.getBool(WeftSettings.transcriptionAutoRun),
          onChanged: (value) {
            settings.setBool(WeftSettings.transcriptionAutoRun, value: value);
            changed();
          },
          contentPadding: EdgeInsets.zero,
        ),
        if (networks.isNotEmpty) ...[
          const SizedBox(height: WeftSpace.md),
          SettingsSectionHeader(
            title: l10n.settingsNetworksSectionTitle,
            subtitle: l10n.aiVoiceNetworksSubtitle,
          ),
          for (final network in networks)
            NetworkToggleRow(
              network: network,
              allowed: !excluded.contains(network.id),
              onChanged: (allowed) {
                setTranscriptionExcludedNetworks(settings, {
                  ...excluded.where((id) => id != network.id),
                  if (!allowed) network.id,
                });
                changed();
              },
            ),
        ],
      ],
    );
  }
}
