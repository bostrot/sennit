import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_search/weft_search.dart'
    show OpenAiCompatibleEmbeddingProvider;
import 'package:weft_store/weft_store.dart';
import 'package:weft_transcribe/weft_transcribe.dart';

import '../../app/a11y.dart';
import '../../app/billing_providers.dart';
import '../../app/llm_settings.dart';
import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../../services/ai/llm_budget.dart';
import '../../services/ai/llm_limits.dart';
import '../../services/ai/llm_request.dart' show isHostedLlm;
import '../../services/ai/on_device/device_memory.dart';
import '../../services/ai/on_device/on_device_models.dart';
import '../../services/ai/smart_replies.dart' show probeLlm;
import '../../services/transcription/transcription_languages.dart';
import 'models_screen.dart';
import 'on_device_model_panel.dart';
import 'pro_screen.dart' show SennitAiUsageLine, pushProScreen;
import 'settings_section.dart';

/// The three endpoints this screen configures, as "copy from" names them.
enum _Endpoint {
  embeddings('embeddings'),
  transcription('whisper'),
  llm('llm');

  const _Endpoint(this.testKey);

  /// The key this endpoint's test result is filed under.
  final String testKey;
}

/// Where the AI features' answers are written.
enum _LlmProvider { server, onDevice, sennitAi }

/// Configuration for the user's own transcription and embedding endpoints.
///
/// Both are off by default and gated behind an explicit warning: enabling them
/// sends decrypted message content to whatever endpoint is configured, which
/// undoes E2EE for that content. The warning states this plainly rather than
/// hiding it in a tooltip.
class EndpointsScreen extends ConsumerStatefulWidget {
  const EndpointsScreen({super.key});

  @override
  ConsumerState<EndpointsScreen> createState() => _EndpointsScreenState();
}

class _EndpointsScreenState extends ConsumerState<EndpointsScreen> {
  late final SettingsStore _settings = ref.read(storesProvider).settings;

  late bool _embeddingEnabled = _settings.getBool(
    WeftSettings.embeddingEnabled,
  );
  late final _embeddingUrl = TextEditingController(
    text: _settings.getString(WeftSettings.embeddingBaseUrl) ?? '',
  );
  late final _embeddingModel = TextEditingController(
    text: _settings.getString(WeftSettings.embeddingModel) ?? '',
  );
  late final _embeddingDims = TextEditingController(
    // l10n-ignore: a number in a text field.
    text: '${_settings.getInt('search.embedding_dimensions') ?? 1536}',
  );
  final _embeddingKey = TextEditingController();

  late bool _sttEnabled = _settings.getBool(WeftSettings.transcriptionEnabled);
  late bool _sttAuto = _settings.getBool(WeftSettings.transcriptionAutoRun);
  late final _sttUrl = TextEditingController(
    text: _settings.getString(WeftSettings.transcriptionBaseUrl) ?? '',
  );
  late final _sttModel = TextEditingController(
    text: _settings.getString(WeftSettings.transcriptionModel) ?? 'whisper-1',
  );
  final _sttKey = TextEditingController();

  /// Empty for "detect it": the dropdown needs a non-null value to select.
  late String _sttLanguage =
      _settings.getString(WeftSettings.transcriptionLanguage) ?? '';

  /// Where the AI features run: the user's server, this device, or Sennit
  /// AI.
  late _LlmProvider _provider =
      sennitAiSelected(_settings, enabled: ref.read(sennitAiEnabledProvider))
      ? _LlmProvider.sennitAi
      : onDeviceLlmModelOf(_settings) != null
      ? _LlmProvider.onDevice
      : _LlmProvider.server;

  bool get _onDevice => _provider == _LlmProvider.onDevice;

  /// The on-device model picked; the larger one unless this device has too
  /// little memory for it.
  late OnDeviceLlmSpec _onDeviceModel =
      onDeviceLlmModelOf(_settings) ??
      (ramFitFor(OnDeviceLlmSpec.bonsai8b, deviceMemoryBytes()) ==
              OnDeviceRamFit.tooLittle
          ? OnDeviceLlmSpec.ternaryBonsai2b
          : OnDeviceLlmSpec.bonsai8b);

  late bool _onDeviceMobileData = _settings.getBool(
    WeftSettings.onDeviceLlmMobileData,
  );

  /// The context the user set for each on-device model, edited in one field.
  late final _onDeviceContext = TextEditingController(
    text: _onDeviceContextFor(_onDeviceModel),
  );

  String _onDeviceContextFor(OnDeviceLlmSpec spec) =>
      llmModelSettingsOf(
        _settings,
        baseUrl: kOnDeviceLlmBaseUrl,
        model: spec.id,
      ).contextTokens?.toString() ??
      '';

  late final _llmUrl = TextEditingController(
    text: _settings.getString(WeftSettings.llmBaseUrl) ?? '',
  );
  late final _llmModel = TextEditingController(
    text: _settings.getString(WeftSettings.llmModel) ?? '',
  );
  final _llmKey = TextEditingController();
  late final _llmSuggestionModel = TextEditingController(
    text: _settings.getString(WeftSettings.llmSuggestionModel) ?? '',
  );

  /// What is stored for the model as it was when the screen opened; the
  /// detected numbers in it are replaced by [_detect].
  late LlmModelSettings _llmLimits = llmModelSettingsOf(
    _settings,
    baseUrl: _llmUrl.text,
    model: _llmModel.text,
  );
  late final _llmContext = TextEditingController(
    text: _llmLimits.contextTokens?.toString() ?? '',
  );
  late final _llmAnswer = TextEditingController(
    text: _llmLimits.answerTokens?.toString() ?? '',
  );
  late bool? _llmThinking = _llmLimits.thinking;

  /// The address and model [_llmLimits] was detected for, so a detection is
  /// not carried over to a model it was not about.
  late String _limitsFor = LlmModelSettings.keyFor(
    _llmUrl.text,
    _llmModel.text,
  );

  @override
  void initState() {
    super.initState();
    _controllers;
    // Nothing detected for the configured model yet: ask now, so the numbers
    // shown are the server's and not the fallback.
    if (_llmLimits.detectedFrom == null &&
        _llmUrl.text.trim().isNotEmpty &&
        _llmModel.text.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runTest(_limitsTestKey, _detect);
      });
    }
  }

  /// Every controller, for [initState] to create and [dispose] to free.
  ///
  /// Created up front: they are `late`, and one the screen never showed —
  /// a section switched off, the provider not picked — would otherwise first
  /// be built in [dispose], reading a settings store that may be closed by
  /// then.
  List<TextEditingController> get _controllers => [
    _embeddingUrl,
    _embeddingModel,
    _embeddingDims,
    _embeddingKey,
    _sttUrl,
    _sttModel,
    _sttKey,
    _llmUrl,
    _llmModel,
    _llmKey,
    _llmSuggestionModel,
    _llmContext,
    _llmAnswer,
    _onDeviceContext,
  ];

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  /// Fills [to]'s address and key from [from]'s.
  ///
  /// One server usually answers for all three — an Ollama or LM Studio box
  /// speaks embeddings, chat and often Whisper on the same base URL — and
  /// typing it three times is how the three drift apart. Copies what is
  /// *typed* in [from], falling back to its stored key: the key field is
  /// blank for "keep the current one", so the typed text alone would copy
  /// nothing from an endpoint that was set up last week.
  ///
  /// The model is left alone on purpose. It is the one field that is never
  /// the same between an embedding, a speech and a chat endpoint.
  void _copyEndpoint(_Endpoint from, _Endpoint to) {
    final stores = ref.read(storesProvider);
    final (fromUrl, fromKey, storedKey) = switch (from) {
      _Endpoint.embeddings => (
        _embeddingUrl,
        _embeddingKey,
        stores.embeddingApiKey,
      ),
      _Endpoint.transcription => (_sttUrl, _sttKey, stores.transcriptionApiKey),
      _Endpoint.llm => (_llmUrl, _llmKey, stores.llmApiKey),
    };
    final (toUrl, toKey) = switch (to) {
      _Endpoint.embeddings => (_embeddingUrl, _embeddingKey),
      _Endpoint.transcription => (_sttUrl, _sttKey),
      _Endpoint.llm => (_llmUrl, _llmKey),
    };
    final key = fromKey.text.isNotEmpty ? fromKey.text : (storedKey ?? '');
    setState(() {
      toUrl.text = fromUrl.text.trim();
      if (key.isNotEmpty) toKey.text = key;
      // Whatever the last test said, it said about the old address.
      _testResult.remove(to.testKey);
    });
  }

  Widget _copyRow(_Endpoint target) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.sm),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: MenuAnchor(
          menuChildren: [
            for (final source in _Endpoint.values)
              if (source != target)
                MenuItemButton(
                  onPressed: () => _copyEndpoint(source, target),
                  child: Text(switch (source) {
                    _Endpoint.embeddings => l10n.endpointsEmbeddingsTitle,
                    _Endpoint.transcription => l10n.endpointsTranscriptionTitle,
                    _Endpoint.llm => l10n.endpointsLlmTitle,
                  }),
                ),
          ],
          builder: (context, controller, _) => TextButton.icon(
            key: ValueKey('copy-into-${target.name}'),
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
            icon: const Icon(Icons.content_copy_rounded, size: 16),
            label: Text(l10n.endpointsCopyFrom),
          ),
        ),
      ),
    );
  }

  final Map<String, String?> _testResult = {};
  final Set<String> _testing = {};

  Future<void> _runTest(String key, Future<String?> Function() probe) async {
    setState(() {
      _testing.add(key);
      _testResult.remove(key);
    });
    String? result;
    try {
      result = await probe();
    } on Object catch (error) {
      result = '$error';
    }
    if (!mounted) return;
    setState(() {
      _testing.remove(key);
      _testResult[key] = result;
    });
  }

  /// Probes run against what is *typed*, saved or not — testing is why the
  /// fields are being filled in.
  Future<String?> _probeEmbeddings() async {
    final uri = Uri.tryParse(_embeddingUrl.text.trim());
    if (uri == null || uri.host.isEmpty) return 'Enter a base URL first';
    final provider = OpenAiCompatibleEmbeddingProvider(
      baseUrl: uri,
      modelId: _embeddingModel.text.trim(),
      dimensions: int.tryParse(_embeddingDims.text) ?? 1536,
      apiKey: _embeddingKey.text.isNotEmpty
          ? _embeddingKey.text
          : ref.read(storesProvider).embeddingApiKey,
    );
    try {
      final vectors = await provider.embed(['connection test']);
      if (vectors.isEmpty || vectors.first.isEmpty) {
        return 'The server answered without a vector';
      }
      return null;
    } finally {
      provider.dispose();
    }
  }

  Future<String?> _probeLlmEndpoint() => probeLlm(
    baseUrl: _llmUrl.text,
    model: _llmModel.text,
    apiKey: _llmKey.text.isNotEmpty
        ? _llmKey.text
        : ref.read(storesProvider).llmApiKey,
  );

  static const String _limitsTestKey = 'llm-limits';

  /// The stored settings for the model typed in now — what the screen opened
  /// with when it is the same one, and that model's own otherwise.
  LlmModelSettings _limitsForTyped() {
    final key = LlmModelSettings.keyFor(_llmUrl.text, _llmModel.text);
    if (key == _limitsFor) return _llmLimits;
    return llmModelSettingsOf(
      _settings,
      baseUrl: _llmUrl.text,
      model: _llmModel.text,
    );
  }

  /// Asks the server typed in for the model's limits. Its result line is the
  /// one beside the Detect button: what was found, or that nothing was.
  Future<String?> _detect() async {
    final url = _llmUrl.text.trim();
    final model = _llmModel.text.trim();
    if (url.isEmpty || model.isEmpty) return null;
    final limits = await detectLlmLimits(
      baseUrl: url,
      model: model,
      apiKey: _llmKey.text.isNotEmpty
          ? _llmKey.text
          : ref.read(storesProvider).llmApiKey,
    );
    if (!mounted) return null;
    setState(() {
      _llmLimits = withDetected(_limitsForTyped(), limits);
      _limitsFor = LlmModelSettings.keyFor(url, model);
    });
    // Not an error: the fields below say what is assumed instead.
    return null;
  }

  Future<String?> _probeWhisper() async {
    final provider = buildTranscriptionProvider(
      TranscriptionSettings(
        enabled: true,
        backend: TranscriptionBackend.fromId(
          _settings.getString(WeftSettings.transcriptionProvider),
        ),
        baseUrl: _sttUrl.text.trim(),
        model: _sttModel.text.trim(),
        autoTranscribe: false,
      ),
      apiKey: _sttKey.text.isNotEmpty
          ? _sttKey.text
          : ref.read(storesProvider).transcriptionApiKey,
    );
    if (provider == null) return 'Enter a base URL first';
    try {
      // A quarter second of valid silence: enough for the server to accept
      // and answer, without a real message leaving this phone.
      await provider.transcribe(
        TranscriptionRequest(
          audio: _silentWav(),
          filename: 'probe.wav',
          mimeType: 'audio/wav',
        ),
      );
      return null;
    } on TranscriptionException catch (e) {
      // "Nothing recognisable" from a silence probe IS the success case.
      final message = e.message.toLowerCase();
      if (message.contains('nothing') || message.contains('recognis')) {
        return null;
      }
      return e.message;
    } finally {
      provider.dispose();
    }
  }

  /// 16 kHz mono 16-bit PCM silence, 0.25 s, with a correct RIFF header.
  static Uint8List _silentWav() {
    const sampleRate = 16000;
    const samples = sampleRate ~/ 4;
    const dataBytes = samples * 2;
    final bytes = BytesBuilder();
    void ascii(String s) => bytes.add(s.codeUnits);
    void u32(int v) => bytes.add([
      v & 0xff,
      (v >> 8) & 0xff,
      (v >> 16) & 0xff,
      (v >> 24) & 0xff,
    ]);
    void u16(int v) => bytes.add([v & 0xff, (v >> 8) & 0xff]);
    ascii('RIFF');
    u32(36 + dataBytes);
    ascii('WAVE');
    ascii('fmt ');
    u32(16);
    u16(1);
    u16(1);
    u32(sampleRate);
    u32(sampleRate * 2);
    u16(2);
    u16(16);
    ascii('data');
    u32(dataBytes);
    bytes.add(Uint8List(dataBytes));
    return bytes.toBytes();
  }

  Widget _testRow(String key, Future<String?> Function() probe) {
    final busy = _testing.contains(key);
    final hasResult = _testResult.containsKey(key);
    final result = _testResult[key];
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.md),
      child: Row(
        children: [
          OutlinedButton.icon(
            onPressed: busy ? null : () => _runTest(key, probe),
            icon: busy
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.network_check_rounded, size: 16),
            label: Text(context.l10n.endpointsTestConnection),
          ),
          const SizedBox(width: WeftSpace.md),
          if (hasResult)
            Expanded(
              child: Text(
                result ?? context.l10n.endpointsConnected,
                style: context.text.bodySmall?.copyWith(
                  color: result == null
                      ? context.palette.online
                      : context.colors.error,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final stores = ref.read(storesProvider);
    final oldModel = _settings.getString(WeftSettings.embeddingModel);

    // Every plain setting first, then the keychain. The keys go through the
    // system keychain, which can refuse (macOS is touchy about it for apps
    // signed the development way) — and one refusal used to abort this whole
    // method halfway, silently losing every section after the one that
    // threw. Now a keychain failure loses only the key it was for, and says
    // so.
    _settings.setBool(WeftSettings.embeddingEnabled, value: _embeddingEnabled);
    _settings.setString(
      WeftSettings.embeddingBaseUrl,
      _embeddingUrl.text.trim(),
    );
    _settings.setString(
      WeftSettings.embeddingModel,
      _embeddingModel.text.trim(),
    );
    _settings.setInt(
      'search.embedding_dimensions',
      int.tryParse(_embeddingDims.text) ?? 1536,
    );
    _settings.setBool(WeftSettings.transcriptionEnabled, value: _sttEnabled);
    _settings.setBool(WeftSettings.transcriptionAutoRun, value: _sttAuto);
    _settings.setString(WeftSettings.transcriptionBaseUrl, _sttUrl.text.trim());
    _settings.setString(WeftSettings.transcriptionModel, _sttModel.text.trim());
    if (_sttLanguage.isEmpty) {
      _settings.remove(WeftSettings.transcriptionLanguage);
    } else {
      _settings.setString(WeftSettings.transcriptionLanguage, _sttLanguage);
    }
    _settings.setString(WeftSettings.llmBaseUrl, _llmUrl.text.trim());
    _settings.setString(WeftSettings.llmModel, _llmModel.text.trim());
    _settings.setString(
      WeftSettings.llmSuggestionModel,
      _llmSuggestionModel.text.trim(),
    );
    int? tokens(TextEditingController c) {
      final n = int.tryParse(c.text.replaceAll(RegExp(r'[^0-9]'), ''));
      return n != null && n > 0 ? n : null;
    }

    // The server's settings stay as they are while the device's model or
    // Sennit AI is in use, so switching back finds them where they were.
    if (ref.read(sennitAiEnabledProvider)) {
      _settings.setBool(
        WeftSettings.sennitAi,
        value: _provider == _LlmProvider.sennitAi,
      );
    }
    if (onDeviceLlmSupported) {
      _settings.setString(
        WeftSettings.onDeviceLlmModel,
        _onDevice ? _onDeviceModel.id : '',
      );
      _settings.setBool(
        WeftSettings.onDeviceLlmMobileData,
        value: _onDeviceMobileData,
      );
      if (_onDevice) {
        // The window the user asked for, and the most this device's memory
        // holds as the detected one: the budgets take the smaller.
        storeLlmModelSettings(
          _settings,
          baseUrl: kOnDeviceLlmBaseUrl,
          model: _onDeviceModel.id,
          value:
              llmModelSettingsOf(
                _settings,
                baseUrl: kOnDeviceLlmBaseUrl,
                model: _onDeviceModel.id,
              ).copyWith(
                contextTokens: () => tokens(_onDeviceContext),
                detectedContextTokens: () =>
                    onDeviceContextCap(_onDeviceModel, deviceMemoryBytes()),
                detectedFrom: () => 'on-device',
              ),
        );
      }
    }
    if (_llmUrl.text.trim().isNotEmpty && _llmModel.text.trim().isNotEmpty) {
      storeLlmModelSettings(
        _settings,
        baseUrl: _llmUrl.text,
        model: _llmModel.text,
        value: _limitsForTyped().copyWith(
          contextTokens: () => tokens(_llmContext),
          answerTokens: () => tokens(_llmAnswer),
          thinking: () => _llmThinking,
        ),
      );
    }

    final keyFailures = <String>[];
    Future<void> writeKey(
      String label,
      String value,
      Future<void> Function(String) write,
    ) async {
      if (value.isEmpty) return;
      try {
        await write(value);
      } on Object catch (error) {
        debugPrint('weft: $label API key not stored: $error');
        keyFailures.add(label);
      }
    }

    await writeKey('embeddings', _embeddingKey.text, stores.setEmbeddingApiKey);
    await writeKey(
      'transcription',
      _sttKey.text,
      stores.setTranscriptionApiKey,
    );
    await writeKey('LLM', _llmKey.text, stores.setLlmApiKey);

    // A model change invalidates every stored vector: different models share
    // no coordinate space, and mixing them silently corrupts ranking.
    final newModel = _embeddingModel.text.trim();
    if (oldModel != null && oldModel.isNotEmpty && oldModel != newModel) {
      stores.search.reindexEmbeddings();
    }

    ref.read(settingsRevisionProvider.notifier).bump();
    if (!mounted) return;
    if (keyFailures.isNotEmpty) {
      showWeftMessage(
        context,
        context.l10n.endpointsKeychainRefused(keyFailures.join(', ')),
      );
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: WeftAppBar(
        title: Text(context.l10n.endpointsTitle),
        actions: [
          TextButton(onPressed: _save, child: Text(context.l10n.commonSave)),
          const SizedBox(width: WeftSpace.sm),
        ],
      ),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            PrivacyNotice(message: context.l10n.endpointsNotice),
            const SizedBox(height: WeftSpace.lg),
            Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: const Icon(Icons.download_for_offline_outlined),
                title: Text(context.l10n.modelsTitle),
                subtitle: Text(context.l10n.endpointsLocalModelsSubtitle),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const ModelsScreen()),
                ),
              ),
            ),
            const SizedBox(height: WeftSpace.xl),

            SettingsSectionHeader(
              title: context.l10n.endpointsEmbeddingsTitle,
              subtitle: context.l10n.endpointsEmbeddingsSubtitle,
            ),
            SwitchListTile(
              title: PrivacyGatedTitle(
                title: context.l10n.endpointsEnableEmbeddings,
                warning: context.l10n.endpointsEnableEmbeddingsWarning,
              ),
              value: _embeddingEnabled,
              onChanged: (v) => setState(() => _embeddingEnabled = v),
              contentPadding: EdgeInsets.zero,
            ),
            if (_embeddingEnabled) ...[
              _field(
                _embeddingUrl,
                context.l10n.settingsBaseUrlField,
                hint: 'http://localhost:8080/v1',
              ),
              _field(
                _embeddingModel,
                context.l10n.settingsModelField,
                hint: 'text-embedding-3-small',
              ),
              _field(
                _embeddingDims,
                context.l10n.settingsDimensionsField,
                hint: '1536',
                number: true,
              ),
              _field(
                _embeddingKey,
                context.l10n.settingsApiKeyField,
                secret: true,
                hint: context.l10n.settingsKeepCurrentKeyHint,
              ),
              _copyRow(_Endpoint.embeddings),
              _testRow(_Endpoint.embeddings.testKey, _probeEmbeddings),
            ],
            const SizedBox(height: WeftSpace.xl),

            SettingsSectionHeader(
              title: context.l10n.endpointsTranscriptionTitle,
              subtitle: context.l10n.endpointsTranscriptionSubtitle,
            ),
            SwitchListTile(
              title: PrivacyGatedTitle(
                title: context.l10n.endpointsEnableTranscription,
                warning: context.l10n.endpointsEnableTranscriptionWarning,
              ),
              value: _sttEnabled,
              onChanged: (v) => setState(() => _sttEnabled = v),
              contentPadding: EdgeInsets.zero,
            ),
            if (_sttEnabled) ...[
              _field(
                _sttUrl,
                context.l10n.settingsBaseUrlField,
                hint: 'http://localhost:9000/v1',
              ),
              _field(
                _sttModel,
                context.l10n.settingsModelField,
                hint: 'whisper-1',
              ),
              _field(
                _sttKey,
                context.l10n.settingsApiKeyField,
                secret: true,
                hint: context.l10n.settingsKeepCurrentKeyHint,
              ),
              _copyRow(_Endpoint.transcription),
              _testRow(_Endpoint.transcription.testKey, _probeWhisper),
              SwitchListTile(
                title: Text(context.l10n.endpointsAutoTranscribeTitle),
                subtitle: Text(context.l10n.endpointsAutoTranscribeSubtitle),
                value: _sttAuto,
                onChanged: (v) => setState(() => _sttAuto = v),
                contentPadding: EdgeInsets.zero,
              ),
            ],
            // Outside the switch: an on-device model reads the same setting,
            // and it is the only transcription a user without an endpoint has.
            _languageField(),
            const SizedBox(height: WeftSpace.xl),

            SettingsSectionHeader(
              title: context.l10n.endpointsLlmTitle,
              subtitle: context.l10n.endpointsLlmSubtitle,
            ),
            if (onDeviceLlmSupported || ref.watch(sennitAiEnabledProvider)) ...[
              _providerPicker(),
              const SizedBox(height: WeftSpace.md),
            ],
            if (_provider == _LlmProvider.sennitAi)
              const _SennitAiPanel()
            else if (onDeviceLlmSupported && _onDevice)
              OnDeviceModelPanel(
                selected: _onDeviceModel,
                onSelect: (spec) => setState(() {
                  _onDeviceModel = spec;
                  _onDeviceContext.text = _onDeviceContextFor(spec);
                }),
                mobileData: _onDeviceMobileData,
                onMobileData: (v) => setState(() => _onDeviceMobileData = v),
                contextField: _onDeviceContext,
              )
            else ...[
              _field(
                _llmUrl,
                context.l10n.settingsBaseUrlField,
                hint: 'http://localhost:11434/v1',
              ),
              _field(
                _llmModel,
                context.l10n.settingsModelField,
                hint: 'llama3.2',
              ),
              _field(
                _llmKey,
                context.l10n.settingsApiKeyField,
                secret: true,
                hint: context.l10n.settingsKeepCurrentKeyHint,
              ),
              _copyRow(_Endpoint.llm),
              _testRow(_Endpoint.llm.testKey, _probeLlmEndpoint),
              ..._limitsSection(),
            ],
          ],
        ),
      ),
    );
  }

  /// Server, this device or Sennit AI: where every AI feature's answers are
  /// written.
  Widget _providerPicker() {
    final l10n = context.l10n;
    return Semantics(
      label: l10n.endpointsLlmProvider,
      container: true,
      child: SegmentedButton<_LlmProvider>(
        key: const ValueKey('llm-provider'),
        segments: [
          ButtonSegment(
            value: _LlmProvider.server,
            icon: const Icon(Icons.dns_outlined),
            label: Text(l10n.endpointsLlmProviderServer),
          ),
          if (onDeviceLlmSupported)
            ButtonSegment(
              value: _LlmProvider.onDevice,
              icon: const Icon(Icons.smartphone_rounded),
              label: Text(l10n.endpointsLlmProviderOnDevice),
            ),
          if (ref.watch(sennitAiEnabledProvider))
            ButtonSegment(
              value: _LlmProvider.sennitAi,
              icon: const Icon(Icons.cloud_outlined),
              label: Text(l10n.endpointsLlmProviderSennitAi),
            ),
        ],
        selected: {_provider},
        onSelectionChanged: (choice) =>
            setState(() => _provider = choice.first),
      ),
    );
  }

  /// The model's context window, answer length and whether it thinks: the
  /// numbers every AI feature sizes what it sends and asks for by.
  List<Widget> _limitsSection() {
    final l10n = context.l10n;
    final limits = _limitsForTyped();
    final hosted = isHostedLlm(_llmUrl.text);
    final defaults = LlmBudget.resolve(
      _llmUrl.text,
      limits.copyWith(answerTokens: () => null, thinking: () => null),
    );
    final detected = limits.detectedContextTokens;
    final busy = _testing.contains(_limitsTestKey);
    final tried = _testResult.containsKey(_limitsTestKey);
    String count(int? n) => n == null ? '–' : '$n';
    return [
      const SizedBox(height: WeftSpace.md),
      SettingsSectionHeader(
        title: l10n.endpointsLimitsTitle,
        subtitle: l10n.endpointsLimitsSubtitle,
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: WeftSpace.md),
        child: TextField(
          key: const ValueKey('llm-context'),
          controller: _llmContext,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: l10n.endpointsContextField,
            hintText: (detected ?? kLlmFallbackContextTokens).toString(),
            helperText: detected != null
                ? l10n.endpointsContextDetected(
                    detected,
                    limits.detectedFrom ?? '',
                  )
                : l10n.endpointsContextFallback(kLlmFallbackContextTokens),
            helperMaxLines: 3,
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: WeftSpace.md),
        child: TextField(
          key: const ValueKey('llm-answer'),
          controller: _llmAnswer,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: l10n.endpointsAnswerField,
            hintText: defaults.answerTokens.toString(),
            helperText: l10n.endpointsAnswerHelper(defaults.answerTokens),
            helperMaxLines: 3,
          ),
        ),
      ),
      SwitchListTile(
        key: const ValueKey('llm-thinking'),
        title: Text(l10n.endpointsThinkingTitle),
        subtitle: Text(l10n.endpointsThinkingSubtitle),
        value: _llmThinking ?? !hosted,
        onChanged: (v) => setState(() => _llmThinking = v),
        contentPadding: EdgeInsets.zero,
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: WeftSpace.md),
        child: TextField(
          key: const ValueKey('llm-suggestion-model'),
          controller: _llmSuggestionModel,
          autocorrect: false,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: l10n.endpointsSuggestionModelField,
            hintText: _llmModel.text.trim(),
            helperText: l10n.endpointsSuggestionModelHelper,
            helperMaxLines: 4,
          ),
        ),
      ),
      Row(
        children: [
          OutlinedButton.icon(
            key: const ValueKey('llm-detect'),
            onPressed: busy ? null : () => _runTest(_limitsTestKey, _detect),
            icon: busy
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.travel_explore_rounded, size: 16),
            label: Text(l10n.endpointsDetectLimits),
          ),
          const SizedBox(width: WeftSpace.md),
          if (tried && !busy)
            Expanded(
              child: Text(
                limits.detectedFrom == null
                    ? l10n.endpointsLimitsNotDetected
                    : l10n.endpointsLimitsDetected(
                        limits.detectedFrom!,
                        count(limits.detectedContextTokens),
                        count(limits.detectedOutputTokens),
                      ),
                style: context.text.bodySmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    ];
  }

  /// The spoken language sent with every voice message.
  ///
  /// Whisper detects it, so "detect" is the default; Cohere Transcribe cannot,
  /// and an endpoint serving it reads no language as English — German speech
  /// then comes back as an English rendering of what was said.
  Widget _languageField() {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(top: WeftSpace.md),
      child: DropdownButtonFormField<String>(
        key: const ValueKey('transcription-language'),
        initialValue: _sttLanguage,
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
          if (_sttLanguage.isNotEmpty &&
              !kTranscriptionLanguages.containsKey(_sttLanguage))
            DropdownMenuItem(value: _sttLanguage, child: Text(_sttLanguage)),
          for (final entry in kTranscriptionLanguages.entries)
            DropdownMenuItem(value: entry.key, child: Text(entry.value)),
        ],
        onChanged: (value) => setState(() => _sttLanguage = value ?? ''),
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    bool secret = false,
    bool number = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.md),
      child: TextField(
        controller: controller,
        obscureText: secret,
        autocorrect: false,
        keyboardType: number ? TextInputType.number : TextInputType.url,
        decoration: InputDecoration(labelText: label, hintText: hint),
      ),
    );
  }
}

/// Sennit AI as a provider: where it runs, and whether it is paid for.
class _SennitAiPanel extends ConsumerWidget {
  const _SennitAiPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final subscribed = ref.watch(proControllerProvider).subscribed();
    return Column(
      key: const ValueKey('sennit-ai-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.sennitAiProviderBody, style: context.text.bodyMedium),
        const SizedBox(height: WeftSpace.md),
        if (subscribed) ...[
          Text(l10n.sennitAiProviderActive, style: context.text.titleSmall),
          const SennitAiUsageLine(),
        ] else ...[
          Text(l10n.sennitAiProviderInactive, style: context.text.bodySmall),
          const SizedBox(height: WeftSpace.sm),
          FilledButton(
            onPressed: () => pushProScreen(context),
            child: Text(l10n.sennitAiSubscribe),
          ),
        ],
      ],
    );
  }
}
