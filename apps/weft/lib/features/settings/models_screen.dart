import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import 'package:weft_store/weft_store.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/long_task_notice.dart';
import '../../app/stores.dart';
import '../../services/ai/on_device/on_device_models.dart';
import '../../services/attachments/chat_prefetch.dart'
    show activeNetworkMetered;
import '../../services/background/background_work.dart';
import '../../services/models/model_catalog.dart';
import '../../services/models/model_installer.dart';
import '../../services/transcription/local_cohere.dart';
import '../../services/transcription/on_device_speech.dart';
import 'on_device_model_panel.dart';
import 'settings_section.dart';

final modelInstallerProvider = Provider<ModelInstaller>((ref) {
  final installer = ModelInstaller(
    work: ref.watch(backgroundWorkProvider),
    metered: activeNetworkMetered,
  );
  ref.onDispose(installer.dispose);
  return installer;
});

/// Local models: download, progress, delete, and which one does what.
///
/// Every model that runs on the device is here — the chat models that write
/// the AI features' answers, and the search and voice models — so there is
/// one place to see what is taking space and what is in use.
///
/// Downloads run through the OS download service, so they continue with the
/// app backgrounded and show a system notification — leaving this screen, or
/// the app, does not lose a 190 MB download at 60%.
class ModelsScreen extends ConsumerStatefulWidget {
  const ModelsScreen({super.key});

  @override
  ConsumerState<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends ConsumerState<ModelsScreen> {
  StreamSubscription<String>? _updates;

  @override
  void initState() {
    super.initState();
    final installer = ref.read(modelInstallerProvider);
    _updates = installer.updates.listen((_) {
      if (mounted) setState(() {});
    });
    installer.refresh();
  }

  @override
  void dispose() {
    _updates?.cancel();
    super.dispose();
  }

  String? get _selectedVoiceModel => ref
      .read(storesProvider)
      .settings
      .getString(WeftSettings.transcriptionLocalModel);

  String? get _selectedSearchModel => ref
      .read(storesProvider)
      .settings
      .getString(WeftSettings.embeddingLocalModel);

  /// Selecting a model makes on-device transcription take precedence over any
  /// configured endpoint — the private option wins once it is available.
  void _useForVoice(String? id) {
    ref
        .read(storesProvider)
        .settings
        .setString(WeftSettings.transcriptionLocalModel, id ?? '');
    ref.read(settingsRevisionProvider.notifier).bump();
    setState(() {});
  }

  /// Same rule for search, with one extra consequence: vectors from different
  /// models share no coordinate space, so switching what embeds also wipes the
  /// stored vectors and re-queues every message for the new model.
  void _useForSearch(String? id) {
    final stores = ref.read(storesProvider);
    final previous = stores.settings.getString(
      WeftSettings.embeddingLocalModel,
    );
    if ((previous ?? '') == (id ?? '')) return;

    stores.settings.setString(WeftSettings.embeddingLocalModel, id ?? '');
    stores.search.reindexEmbeddings();
    ref.read(settingsRevisionProvider.notifier).bump();
    setState(() {});
  }

  /// The languages voice messages are likely to be in: the one set for them,
  /// or else the app's and the device's.
  List<String> _spokenLanguages(BuildContext context) {
    final set = ref
        .read(storesProvider)
        .settings
        .getString(WeftSettings.transcriptionLanguage);
    if (set != null && set.isNotEmpty) return [set];
    return [
      Localizations.localeOf(context).languageCode,
      View.of(context).platformDispatcher.locale.languageCode,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final installer = ref.watch(modelInstallerProvider);
    ref.watch(settingsRevisionProvider);
    final recommended = recommendedSpeechModel(
      languages: _spokenLanguages(context),
      cohereRuntimeAvailable: LocalCohereProvider.runtimeAvailable,
    );
    final offered = [
      ...ModelCatalog.withCapability(ModelCapability.embedding),
      ...offeredSpeechModels(
        recommended: recommended,
        inUse: (spec) =>
            _selectedVoiceModel == spec.id ||
            installer.stateOf(spec).phase != ModelPhase.notInstalled ||
            installer.stateOf(spec).isPartial,
        cohereRuntimeAvailable: LocalCohereProvider.runtimeAvailable,
      ),
    ];

    return Scaffold(
      appBar: WeftAppBar(title: Text(context.l10n.modelsTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            ShortText(
              context.l10n.modelsIntro,
              more: context.l10n.modelsMore,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
              below: WeftSpace.lg,
            ),
            // Windows, Linux and the web cannot run a chat model: no section
            // offering one they could download and never use.
            if (onDeviceLlmSupported) ...[
              SettingsSectionHeader(
                title: context.l10n.modelsChatSection,
                subtitle: context.l10n.endpointsOnDeviceIntro,
              ),
              const OnDeviceModelPanel(),
              const SizedBox(height: WeftSpace.xl),
              SettingsSectionHeader(
                title: context.l10n.modelsSearchVoiceSection,
                subtitle: context.l10n.modelsSearchVoiceSubtitle,
              ),
            ],
            for (final spec in offered)
              ModelCard(
                spec: spec,
                state: installer.stateOf(spec),
                recommended: spec.id == recommended.id,
                description: modelDescription(context, spec),
                onInstall: () {
                  unawaited(installer.install(spec));
                  unawaited(askForTaskNotifications(context, ref));
                },
                onCancel: () => installer.cancel(spec),
                onDelete: () async {
                  if (_selectedVoiceModel == spec.id) _useForVoice(null);
                  if (_selectedSearchModel == spec.id) _useForSearch(null);
                  await installer.delete(spec);
                },
                toggles: [
                  if (spec.capability == ModelCapability.speechToText)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(context.l10n.modelsUseForVoiceTitle),
                      subtitle: Text(context.l10n.modelsUseForVoiceSubtitle),
                      value: _selectedVoiceModel == spec.id,
                      onChanged: (_) => _useForVoice(
                        _selectedVoiceModel == spec.id ? null : spec.id,
                      ),
                    ),
                  if (spec.capability == ModelCapability.embedding)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(context.l10n.modelsUseForSearchTitle),
                      subtitle: Text(context.l10n.modelsUseForSearchSubtitle),
                      value: _selectedSearchModel == spec.id,
                      onChanged: (_) => _useForSearch(
                        _selectedSearchModel == spec.id ? null : spec.id,
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// What a model is, in the reader's language where the app has words for it.
String modelDescription(BuildContext context, ModelSpec spec) =>
    switch (spec.text) {
      ModelText.cohereNano => context.l10n.modelsCohereNanoDescription,
      ModelText.whisperSmall => context.l10n.modelsWhisperSmallDescription,
      ModelText.largeChat => context.l10n.endpointsOnDeviceLargeModel,
      ModelText.smallChat => context.l10n.endpointsOnDeviceSmallModel,
      null => spec.description,
    };

/// What [modelDescription] leaves out, for a model that has more to say.
String? modelDescriptionMore(BuildContext context, ModelSpec spec) =>
    spec.text == ModelText.cohereNano
    ? context.l10n.modelsCohereNanoMore
    : null;

/// A model's size in the unit that reads best: megabytes up to a gigabyte.
String modelSizeLabel(int bytes) {
  final mb = bytes / (1024 * 1024);
  return mb >= 1000
      ? '${(mb / 1024).toStringAsFixed(1)} GB'
      : '${mb.round()} MB';
}

/// One model: what it is, what it needs, and its download.
///
/// The same card for a chat, a search and a speech model, so every model on
/// the screen reads the same way; what differs — which feature it is used
/// for — comes in as [toggles], shown once it is installed.
class ModelCard extends StatelessWidget {
  const ModelCard({
    super.key,
    required this.spec,
    required this.state,
    required this.description,
    required this.onInstall,
    required this.onCancel,
    required this.onDelete,
    this.memoryWarning,
    this.memoryWarningIsLoud = false,
    this.waitsForWifi = false,
    this.recommended = false,
    this.toggles = const [],
  });

  final ModelSpec spec;
  final ModelState state;
  final String description;
  final VoidCallback onInstall;
  final VoidCallback onCancel;
  final VoidCallback onDelete;

  /// Said under the description when this device has little memory for the
  /// model; [memoryWarningIsLoud] when it probably has too little.
  final String? memoryWarning;
  final bool memoryWarningIsLoud;

  /// Whether a download that has not started is waiting for Wi-Fi.
  final bool waitsForWifi;

  /// Whether this is the model to take when in doubt.
  final bool recommended;

  /// What the installed model is used for.
  final List<Widget> toggles;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = spec.displayName;
    final total = spec.totalBytes;
    final progress = total == 0
        ? 0.0
        : (state.receivedBytes / total).clamp(0.0, 1.0);
    final (icon, iconLabel) = switch (spec.capability) {
      ModelCapability.embedding => (
        Icons.psychology_outlined,
        l10n.modelsSearchModel,
      ),
      ModelCapability.speechToText => (
        Icons.graphic_eq_rounded,
        l10n.modelsSpeechModel,
      ),
      ModelCapability.chat => (
        Icons.auto_awesome_outlined,
        l10n.modelsChatModel,
      ),
    };
    final muted = context.text.labelSmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    // What a download that did not finish left behind.
    final deletePart = NamedButton(
      label: l10n.modelsDelete(name),
      onPressed: onDelete,
      child: TextButton(onPressed: onDelete, child: Text(l10n.commonDelete)),
    );

    return Card(
      margin: const EdgeInsets.only(bottom: WeftSpace.md),
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // The glyph is the only thing on the card distinguishing a
                // model that does search from one that does speech, and one
                // squiggle is not distinguishable from another by ear.
                Semantics(label: iconLabel, child: Icon(icon, size: 20)),
                const SizedBox(width: WeftSpace.sm),
                Expanded(
                  child: Text(
                    name,
                    style: context.text.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(modelSizeLabel(total), style: muted),
              ],
            ),
            if (recommended) ...[
              const SizedBox(height: WeftSpace.xs),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: context.colors.primaryContainer,
                  borderRadius: WeftRadius.allSm,
                ),
                child: Text(
                  l10n.modelsRecommended,
                  style: context.text.labelSmall?.copyWith(
                    color: context.colors.onPrimaryContainer,
                  ),
                ),
              ),
            ],
            const SizedBox(height: WeftSpace.xs),
            ShortText(
              description,
              more: modelDescriptionMore(context, spec),
              style: context.text.bodySmall,
            ),
            const SizedBox(height: WeftSpace.xs),
            Text(
              l10n.modelsMemoryNeed(modelSizeLabel(spec.memoryBytes)),
              style: muted,
            ),
            if (memoryWarning != null) ...[
              const SizedBox(height: WeftSpace.sm),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.memory_rounded,
                    size: 16,
                    color: memoryWarningIsLoud
                        ? context.colors.error
                        : context.colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: WeftSpace.sm),
                  Expanded(
                    child: Text(
                      memoryWarning!,
                      style: context.text.bodySmall?.copyWith(
                        color: memoryWarningIsLoud
                            ? context.colors.error
                            : null,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: WeftSpace.md),
            switch (state.phase) {
              ModelPhase.downloading => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // A value, not a live region: a download reports progress
                  // many times a second, and a live bar would say all of it.
                  // The user asks "how far along?" by navigating here; the
                  // *end* of the download is what gets announced, below.
                  Semantics(
                    label: l10n.modelsDownloading(name),
                    value: l10n.uploadPercent((progress * 100).round()),
                    child: LinearProgressIndicator(value: progress),
                  ),
                  const SizedBox(height: WeftSpace.sm),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          state.wait == ModelWait.network
                              ? l10n.modelsWaitsForNetwork
                              : state.wait == ModelWait.wifi ||
                                    state.receivedBytes == 0 && waitsForWifi
                              ? l10n.endpointsOnDeviceWaitsForWifi
                              : l10n.modelsBytesOf(
                                  modelSizeLabel(state.receivedBytes),
                                  modelSizeLabel(total),
                                ),
                          style: context.text.labelSmall,
                        ),
                      ),
                      NamedButton(
                        label: l10n.modelsCancelDownload(name),
                        onPressed: onCancel,
                        child: TextButton(
                          onPressed: onCancel,
                          child: Text(l10n.commonCancel),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              ModelPhase.installed => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      // Live: a download ending is a progress bar disappearing,
                      // which is nothing at all if you were not watching it.
                      Semantics(
                        liveRegion: true,
                        label: l10n.modelsInstalledLive(name),
                        excludeSemantics: true,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.check_circle_rounded,
                              size: 18,
                              color: context.palette.online,
                            ),
                            const SizedBox(width: WeftSpace.sm),
                            Text(l10n.modelsInstalled),
                          ],
                        ),
                      ),
                      const Spacer(),
                      NamedButton(
                        label: l10n.modelsDelete(name),
                        onPressed: onDelete,
                        child: TextButton(
                          onPressed: onDelete,
                          child: Text(l10n.commonDelete),
                        ),
                      ),
                    ],
                  ),
                  ...toggles,
                ],
              ),
              ModelPhase.failed => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    liveRegion: true,
                    label: l10n.modelsFailedLive(name, state.error ?? ''),
                    excludeSemantics: true,
                    child: Text(
                      state.error ?? l10n.modelsDownloadFailed,
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.error,
                      ),
                    ),
                  ),
                  const SizedBox(height: WeftSpace.sm),
                  Wrap(
                    spacing: WeftSpace.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NamedButton(
                        label: l10n.modelsRetryDownload(name),
                        onPressed: onInstall,
                        child: FilledButton.tonal(
                          onPressed: onInstall,
                          child: Text(l10n.modelsRetryResumes),
                        ),
                      ),
                      if (state.isPartial) deletePart,
                    ],
                  ),
                ],
              ),
              // Several cards, several buttons reading "Download", one of
              // which is a gigabyte.
              ModelPhase.notInstalled => Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Wrap(
                  spacing: WeftSpace.sm,
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (state.isPartial) deletePart,
                    NamedButton(
                      label: l10n.modelsDownloadNamed(
                        name,
                        modelSizeLabel(total),
                      ),
                      onPressed: onInstall,
                      child: FilledButton.tonalIcon(
                        onPressed: onInstall,
                        icon: const Icon(Icons.download_rounded, size: 18),
                        label: Text(l10n.modelsDownload),
                      ),
                    ),
                  ],
                ),
              ),
            },
          ],
        ),
      ),
    );
  }
}
