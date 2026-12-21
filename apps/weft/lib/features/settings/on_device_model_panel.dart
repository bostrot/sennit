import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/ai_sources.dart';
import '../../app/billing_providers.dart' show sennitAiEnabledProvider;
import '../../app/llm_settings.dart';
import '../../app/localisation.dart';
import '../../app/on_device_llm_providers.dart';
import '../../app/stores.dart';
import '../../services/ai/on_device/device_memory.dart';
import '../../services/ai/on_device/on_device_llm.dart';
import '../../services/ai/on_device/on_device_models.dart';
import '../../services/ai/on_device/qwen_chat_template.dart';
import '../../services/models/model_installer.dart';
import 'models_screen.dart' show ModelCard, modelInstallerProvider;

/// The chat models on the local models screen: their downloads, the memory
/// check, which one writes the AI features' answers, its context window and
/// a speed test.
///
/// Saves as it goes, like the search and voice switches beside it: picking a
/// model here is what moves the AI features from the server to the device,
/// and the endpoints screen only says which one is in use.
class OnDeviceModelPanel extends ConsumerStatefulWidget {
  const OnDeviceModelPanel({super.key, this.ramBytes});

  /// The device's memory; read from the device when null.
  final int? ramBytes;

  @override
  ConsumerState<OnDeviceModelPanel> createState() => _OnDeviceModelPanelState();
}

class _OnDeviceModelPanelState extends ConsumerState<OnDeviceModelPanel> {
  StreamSubscription<String>? _updates;
  late final int? _ram = widget.ramBytes ?? deviceMemoryBytes();
  late final SettingsStore _settings = ref.read(storesProvider).settings;
  late final _context = TextEditingController(text: _contextFor(_inUse));
  bool _testing = false;
  String? _testResult;

  @override
  void initState() {
    super.initState();
    final installer = ref.read(modelInstallerProvider);
    _updates = installer.updates.listen((_) {
      if (mounted) setState(() {});
    });
    unawaited(installer.refresh());
  }

  @override
  void dispose() {
    _updates?.cancel();
    _context.dispose();
    super.dispose();
  }

  /// The model picked on this device, or null.
  OnDeviceLlmSpec? get _inUse => onDeviceLlmModelOf(_settings);

  /// Whether replies run on [_inUse].
  bool get _onDevice =>
      chatSourceOf(
        _settings,
        sennitAiEnabled: ref.read(sennitAiEnabledProvider),
      ) ==
      AiSource.onDevice;

  bool get _mobileData => _settings.getBool(WeftSettings.onDeviceLlmMobileData);

  String _contextFor(OnDeviceLlmSpec? spec) => spec == null
      ? ''
      : llmModelSettingsOf(
              _settings,
              baseUrl: kOnDeviceLlmBaseUrl,
              model: spec.id,
            ).contextTokens?.toString() ??
            '';

  String _description(BuildContext context, OnDeviceLlmSpec spec) {
    final l10n = context.l10n;
    return spec.id == OnDeviceLlmSpec.ternaryBonsai2b.id
        ? l10n.endpointsOnDeviceSmallModel
        : l10n.endpointsOnDeviceLargeModel;
  }

  /// Stores the window typed for [spec], and the most this device's memory
  /// holds as the detected one: the budgets take the smaller.
  void _storeContext(OnDeviceLlmSpec spec) {
    final typed = int.tryParse(_context.text.replaceAll(RegExp(r'[^0-9]'), ''));
    storeLlmModelSettings(
      _settings,
      baseUrl: kOnDeviceLlmBaseUrl,
      model: spec.id,
      value:
          llmModelSettingsOf(
            _settings,
            baseUrl: kOnDeviceLlmBaseUrl,
            model: spec.id,
          ).copyWith(
            contextTokens: () => typed != null && typed > 0 ? typed : null,
            detectedContextTokens: () => onDeviceContextCap(spec, _ram),
            detectedFrom: () => 'on-device',
          ),
    );
  }

  /// At most one model writes the answers. Picking one also makes this
  /// device where replies run — the switch says "use for AI features" —
  /// and none leaves the choice as it is, with no model to run on. The
  /// server's own settings are left as they are, so switching back finds them
  /// where they were.
  void _use(OnDeviceLlmSpec? spec) {
    changeAiSources(ref.read(storesProvider), (settings) {
      settings.setString(WeftSettings.onDeviceLlmModel, spec?.id ?? '');
      if (spec == null) return;
      setAiMainSource(settings, AiSource.onDevice);
      setAiOverride(settings, AiCapability.chat, null);
    }, sennitAiEnabled: ref.read(sennitAiEnabledProvider));
    _context.text = _contextFor(spec);
    if (spec != null) _storeContext(spec);
    ref.read(settingsRevisionProvider.notifier).bump();
    setState(() => _testResult = null);
  }

  void _setMobileData(bool value) {
    _settings.setBool(WeftSettings.onDeviceLlmMobileData, value: value);
    ref.read(settingsRevisionProvider.notifier).bump();
    setState(() {});
  }

  Future<void> _delete(OnDeviceLlmSpec spec) async {
    if (_inUse?.id == spec.id) _use(null);
    // The file goes; the memory it is mapped into must go first.
    await ref.read(onDeviceLlmProvider)?.unload();
    await ref.read(modelInstallerProvider).delete(spec.model);
  }

  Future<void> _test(OnDeviceLlmSpec spec) async {
    final llm = ref.read(onDeviceLlmProvider);
    if (llm == null) return;
    final l10n = context.l10n;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    String result;
    try {
      final answer = await llm.complete(
        modelId: spec.id,
        messages: const [
          ChatTurn('user', 'Write one short, friendly sentence about rain.'),
        ],
        maxTokens: 48,
      );
      result = l10n.endpointsOnDeviceTestResult(
        answer.tokensPerSecond.toStringAsFixed(1),
        (answer.firstTokenTime.inMilliseconds / 1000).toStringAsFixed(1),
      );
    } on OnDeviceLlmException catch (error) {
      result = error.failure == OnDeviceFailure.notInstalled
          ? l10n.endpointsOnDeviceNotDownloaded
          : l10n.endpointsOnDeviceTestFailed(
              error.detail ?? error.failure.name,
            );
    } on Object catch (error) {
      result = l10n.endpointsOnDeviceTestFailed('$error');
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testResult = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final installer = ref.watch(modelInstallerProvider);
    ref.watch(settingsRevisionProvider);
    final ram = _ram;
    final inUse = _inUse;
    final mobileData = _mobileData;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ram != null) ...[
          Text(
            l10n.endpointsOnDeviceMemory(
              (ram / (1024 * 1024 * 1024)).toStringAsFixed(1),
            ),
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: WeftSpace.md),
        ],
        for (final spec in OnDeviceLlmSpec.all)
          ModelCard(
            key: ValueKey('model-${spec.id}'),
            spec: spec.model,
            state: installer.stateOf(spec.model),
            description: _description(context, spec),
            memoryWarning: switch (ramFitFor(spec, ram)) {
              OnDeviceRamFit.tooLittle => l10n.endpointsOnDeviceRamTooLittle,
              OnDeviceRamFit.tight => l10n.endpointsOnDeviceRamTight,
              _ => null,
            },
            memoryWarningIsLoud:
                ramFitFor(spec, ram) == OnDeviceRamFit.tooLittle,
            waitsForWifi: !mobileData,
            onInstall: () =>
                installer.install(spec.model, wifiOnly: !mobileData),
            onCancel: () => installer.cancel(spec.model),
            onDelete: () => _delete(spec),
            toggles: [
              SwitchListTile(
                key: ValueKey('use-${spec.id}'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(l10n.modelsUseForAiTitle),
                subtitle: Text(l10n.modelsUseForAiSubtitle),
                value: _onDevice && inUse?.id == spec.id,
                onChanged: (on) => _use(on ? spec : null),
              ),
            ],
          ),
        SwitchListTile(
          key: const ValueKey('on-device-mobile-data'),
          title: Text(l10n.endpointsOnDeviceMobileDataTitle),
          subtitle: Text(l10n.endpointsOnDeviceMobileDataSubtitle),
          value: mobileData,
          onChanged: _setMobileData,
          contentPadding: EdgeInsets.zero,
        ),
        // The window and the speed test are about the model in use; with
        // none, there is nothing to size or time.
        if (inUse != null) ...[
          const SizedBox(height: WeftSpace.sm),
          TextField(
            key: const ValueKey('on-device-context'),
            controller: _context,
            inputFormatters: const [TabMovesFocusFormatter()],
            keyboardType: TextInputType.number,
            onChanged: (_) => _storeContext(inUse),
            decoration: InputDecoration(
              labelText: l10n.endpointsContextField,
              hintText: math
                  .min(
                    kOnDeviceDefaultContextTokens,
                    onDeviceContextCap(inUse, ram),
                  )
                  .toString(),
              helperText: l10n.endpointsOnDeviceContextHelper(
                onDeviceContextCap(inUse, ram),
              ),
              helperMaxLines: 3,
            ),
          ),
          const SizedBox(height: WeftSpace.md),
          Row(
            children: [
              OutlinedButton.icon(
                key: const ValueKey('on-device-test'),
                onPressed:
                    _testing ||
                        installer.stateOf(inUse.model).phase !=
                            ModelPhase.installed
                    ? null
                    : () => _test(inUse),
                icon: _testing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.speed_rounded, size: 16),
                label: Text(l10n.endpointsOnDeviceTest),
              ),
              const SizedBox(width: WeftSpace.md),
              if (_testResult != null)
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      _testResult!,
                      style: context.text.bodySmall,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
