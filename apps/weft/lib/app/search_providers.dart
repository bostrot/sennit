import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:weft_search/weft_search.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_transcribe/weft_transcribe.dart';

import '../features/settings/models_screen.dart';
import '../services/ai/battery_budget.dart';
import '../services/background/background_work.dart';
import '../services/billing/entitlements.dart';
import '../services/models/model_catalog.dart';
import '../services/search/local_embedding_provider.dart';
import '../services/transcription/local_cohere.dart';
import '../services/transcription/local_whisper.dart';
import '../services/transcription/on_device_speech.dart';
import 'ai_features.dart';
import 'ai_sources.dart';
import '../data/people_directory.dart';
import 'billing_providers.dart';
import 'providers.dart' show chatRepositoryProvider;
import 'l10n_labels.dart';
import 'localisation.dart';
import 'stores.dart';

export '../services/background/background_work.dart'
    show appInForegroundProvider;

/// The embedding provider described by settings, or null when semantic search
/// is not configured. Null is a supported state: the engine falls back to
/// keyword-only, which needs no endpoint at all.
final embeddingProviderProvider = Provider<EmbeddingProvider?>((ref) {
  ref.watch(settingsRevisionProvider);
  // Without it, search is keyword-only — which is the free tier.
  if (!proUnlocked(ref, ProFeature.semanticSearch)) return null;
  if (ref.watch(aiFeatureSwitchedOffProvider(AiFeatureSwitch.smartSearch))) {
    return null;
  }
  final stores = ref.watch(storesProvider);
  final settings = stores.settings;

  // The device and the server in the order [aiSourcesOf] puts them: the
  // device's model first unless the user made their own server the main
  // source, or one alone when search was set apart under Advanced.
  // Constructed synchronously and loaded lazily — whether the files are
  // really on disk is answered at first use, where the error can actually be
  // shown.
  for (final source in aiSourcesOf(settings, AiCapability.search)) {
    if (source == AiSource.onDevice) {
      final local = _localEmbeddings(ref, settings);
      if (local != null) return local;
    } else if (source == AiSource.server) {
      final remote = _serverEmbeddings(ref, stores);
      if (remote != null) return remote;
    }
  }
  return null;
});

LocalEmbeddingProvider? _localEmbeddings(Ref ref, SettingsStore settings) {
  final localId = settings.getString(WeftSettings.embeddingLocalModel);
  if (localId == null || localId.isEmpty) return null;
  final spec = ModelCatalog.byId(localId);
  if (spec == null || spec.capability != ModelCapability.embedding) {
    return null;
  }
  final installer = ref.watch(modelInstallerProvider);
  final local = LocalEmbeddingProvider(
    modelId: spec.id,
    dimensions: ModelCatalog.miniLmDimensions,
    modelFile: () => installer.fileFor(spec, spec.files.first.name),
    vocabFile: () => installer.fileFor(spec, spec.files.last.name),
  );
  ref.onDispose(local.dispose);
  return local;
}

OpenAiCompatibleEmbeddingProvider? _serverEmbeddings(
  Ref ref,
  WeftStores stores,
) {
  final settings = stores.settings;
  if (!settings.getBool(WeftSettings.embeddingEnabled)) return null;

  final baseUrl = settings.getString(WeftSettings.embeddingBaseUrl);
  final uri = baseUrl == null ? null : Uri.tryParse(baseUrl);
  if (uri == null || uri.host.isEmpty) return null;

  final provider = OpenAiCompatibleEmbeddingProvider(
    baseUrl: uri,
    modelId:
        settings.getString(WeftSettings.embeddingModel) ??
        'text-embedding-3-small',
    // Dimensions are model-dependent; stored so a model change can be detected
    // and trigger a reindex instead of mixing incomparable vectors.
    dimensions: settings.getInt('search.embedding_dimensions') ?? 1536,
    apiKey: stores.embeddingApiKey,
  );
  ref.onDispose(provider.dispose);
  return provider;
}

final searchEngineProvider = Provider<SearchEngine>((ref) {
  return SearchEngine(
    backend: ref.watch(storesProvider).search,
    embeddings: ref.watch(embeddingProviderProvider),
    people: (userId) {
      try {
        return ref.read(chatRepositoryProvider).peopleLookup(userId);
      } on Object {
        // No repository yet: the names the index has will do.
        return null;
      }
    },
  );
});

/// The installed on-device speech models voice messages go to, with the
/// path of each, if the user picked one.
///
/// Async because the paths depend on the app-support directory; the UI reads
/// it through [transcriptionProviderProvider], which prefers it over any
/// endpoint — a local model is the only option that keeps voice notes on the
/// device.
final localSpeechModelsProvider =
    FutureProvider<({OnDeviceSpeechPlan plan, Map<String, String> paths})?>((
      ref,
    ) async {
      ref.watch(settingsRevisionProvider);
      final settings = ref.watch(storesProvider).settings;
      final installer = ref.watch(modelInstallerProvider);

      final installed = <String>{
        for (final spec in ModelCatalog.withCapability(
          ModelCapability.speechToText,
        ))
          if (await installer.isInstalled(spec)) spec.id,
      };
      final plan = onDeviceSpeechPlan(
        selectedId: settings.getString(WeftSettings.transcriptionLocalModel),
        installedIds: installed,
        cohereRuntimeAvailable: LocalCohereProvider.runtimeAvailable,
      );
      if (plan == null) return null;

      return (
        plan: plan,
        paths: {
          for (final spec in [plan.primary, ?plan.fallback])
            spec.id: (await installer.fileFor(
              spec,
              spec.files.first.name,
            )).path,
        },
      );
    });

/// A provider for one installed speech model.
TranscriptionProvider _onDeviceSpeech(
  ModelSpec spec,
  String path,
  String? language,
) => switch (spec.speechRuntime) {
  SpeechRuntime.whisper => LocalWhisperProvider(
    modelPath: path,
    languageHint: language,
  ),
  SpeechRuntime.cohere => LocalCohereProvider(modelPath: path),
};

/// The HTTP client every transcription server request goes through.
///
/// Its own provider, kept for the app's life, because the transcription
/// provider is rebuilt on every settings change — a sync from another device,
/// a Pro check, any switch anywhere — and a provider that owned its client
/// closed it on the way out, failing whatever voice message was being sent at
/// that moment with "Connection closed".
final transcriptionHttpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

/// The transcription provider described by settings, or null.
///
/// A `FutureProvider`, not a plain one: resolving an installed on-device model
/// touches the filesystem. Reading that asynchronous answer synchronously
/// (`.value` on a not-yet-loaded future) always yields null, which made the
/// Transcribe action insist no endpoint was configured even with a model
/// installed and selected.
final transcriptionProviderProvider = FutureProvider<TranscriptionProvider?>((
  ref,
) async {
  ref.watch(settingsRevisionProvider);
  if (!proUnlocked(ref, ProFeature.transcription)) return null;
  if (ref.watch(aiFeatureSwitchedOffProvider(AiFeatureSwitch.transcription))) {
    return null;
  }
  final stores = ref.watch(storesProvider);
  final settings = stores.settings;

  // The device and the server in the order [aiSourcesOf] puts them, as for
  // search. A model picked but not installed falls through to the next.
  for (final source in aiSourcesOf(settings, AiCapability.voice)) {
    if (source == AiSource.onDevice) {
      final local = await ref.watch(localSpeechModelsProvider.future);
      if (local != null) {
        final language = settings.getString(WeftSettings.transcriptionLanguage);
        final (:plan, :paths) = local;
        final primary = _onDeviceSpeech(
          plan.primary,
          paths[plan.primary.id]!,
          language,
        );
        final languages = plan.primary.languages;
        // A model that knows only some languages hands the others to
        // Whisper, or says it cannot, instead of guessing in its own.
        final provider = languages == null
            ? primary
            : LanguageRoutingProvider(
                primary: primary,
                primaryLanguages: languages,
                fallback: switch (plan.fallback) {
                  final spec? => _onDeviceSpeech(
                    spec,
                    paths[spec.id]!,
                    language,
                  ),
                  null => null,
                },
                defaultLanguage: language,
              );
        ref.onDispose(provider.dispose);
        return provider;
      }
    } else if (source == AiSource.server) {
      final config = TranscriptionSettings(
        enabled: settings.getBool(WeftSettings.transcriptionEnabled),
        backend: TranscriptionBackend.fromId(
          settings.getString(WeftSettings.transcriptionProvider),
        ),
        baseUrl: settings.getString(WeftSettings.transcriptionBaseUrl),
        model: settings.getString(WeftSettings.transcriptionModel) ?? '',
        languageHint: settings.getString(WeftSettings.transcriptionLanguage),
        autoTranscribe: settings.getBool(WeftSettings.transcriptionAutoRun),
      );
      final provider = buildTranscriptionProvider(
        config,
        apiKey: stores.transcriptionApiKey,
        httpClient: ref.watch(transcriptionHttpClientProvider),
      );
      if (provider != null) {
        ref.onDispose(provider.dispose);
        return provider;
      }
    }
  }
  return null;
});

/// Drains the embedding queue on its own.
///
/// Runs only while an embedding provider is configured; without one the queue
/// simply accumulates, and enabling embeddings later backfills everything that
/// was indexed in the meantime. Once [start]ed it drains at launch, again
/// shortly after anything new is indexed, and after a pause for any failure
/// that was the endpoint's rather than a message's.
///
/// It used to drain only when someone pressed the button on the search
/// screen, which nothing explained: the notice came back every time search was
/// opened, and "Backfill will retry" after a 429 was a promise nobody kept.
/// Choosing a model or an endpoint is the consent — the text leaves the device
/// at that moment or never — so asking again per batch protected nothing.
///
/// Starts only while the app is in front, and a drain that started there goes
/// on after the app is left for as long as [BackgroundWork] may keep it
/// running: a first run over a long history takes many minutes, and nobody
/// waits in front of it. Nothing starts and nothing is retried in the
/// background. It used to be, and an endpoint the phone could not reach in
/// Doze meant a service started and stopped again on every retry, all night.
class EmbeddingBackfill extends ChangeNotifier {
  EmbeddingBackfill({
    required this.store,
    required this.provider,
    this.foreground,
    this.work,
    this.settle = const Duration(seconds: 2),
    this.firstRetry = const Duration(seconds: 30),
    this.maxRetry = const Duration(minutes: 30),
    this.batteryLow = batteryTooLowForExtras,
    this.batteryEvery = const Duration(minutes: 1),
  }) {
    foreground?.addListener(_onForegroundChanged);
  }

  final SearchStore store;
  final EmbeddingProvider provider;

  /// Whether the app is in front, which is the only time a drain starts. Null
  /// drains regardless — tests, and anything with no lifecycle to follow.
  final ValueListenable<bool>? foreground;

  /// Shows a drain that takes a while and keeps it running when the app is
  /// left. Null stops it there.
  final BackgroundWork? work;

  /// How long new work waits for more to arrive: opening a chat indexes a
  /// page of history at once, and one drain should take all of it.
  final Duration settle;

  final Duration firstRetry;
  final Duration maxRetry;

  /// Whether the battery is to be spared, asked every [batteryEvery] while
  /// the app is away: nobody watches it then, and a long history takes hours.
  final Future<bool> Function() batteryLow;
  final Duration batteryEvery;

  /// Stopped to spare the battery, until the app is back.
  bool _sparing = false;
  Stopwatch? _batteryAsked;

  bool _running = false;
  bool _again = false;
  bool _disposed = false;
  Timer? _timer;
  StreamSubscription<void>? _queued;
  Duration? _backoff;
  int _total = 0;

  int get pending => store.pendingEmbeddingCount;

  bool get _inForeground => foreground?.value ?? true;

  BackgroundWorkHandle? _job;

  /// Whether the drain under way may take another batch.
  bool get _mayGoOn =>
      !_disposed &&
      !_held &&
      !_sparing &&
      (_inForeground || (_job != null && (work?.keepsRunning ?? false)));

  /// Paused by the user, until they go on here or come back to the app.
  bool get held => _held;
  bool _held = false;

  /// Stops after the batch under way: the notification's Pause.
  void hold() {
    if (_held || !_running) return;
    _held = true;
    _notify();
  }

  /// Whether a drain is under way right now.
  bool get running => _running;

  /// Why draining stopped and is waiting to try again, or null when it is not.
  String? get pausedReason => _pausedReason;
  String? _pausedReason;

  /// How far through the current drain, 0..1, or null when not draining.
  double? get progress {
    if (!_running || _total == 0) return null;
    return (1 - pending / _total).clamp(0.0, 1.0);
  }

  /// Drains now, and from then on whenever messages are indexed.
  void start() {
    _queued ??= store.embeddingQueued.listen((_) => schedule());
    schedule(Duration.zero);
  }

  /// Asks for a drain after [delay] (default [settle]). A drain already
  /// running goes round again instead, and a pending retry after a failure is
  /// left alone — the endpoint asked for the wait; [retryNow] overrides it.
  ///
  /// In the background it does nothing: coming back to the front drains
  /// whatever arrived meanwhile.
  void schedule([Duration? delay]) {
    if (_disposed || !_inForeground || _held) return;
    if (_running) {
      _again = true;
      return;
    }
    if (_pausedReason != null) return;
    _timer?.cancel();
    _timer = Timer(delay ?? settle, () => unawaited(_drain()));
  }

  /// Leaving stops the clock — a drain under way goes on only as long as
  /// [work] keeps it — and coming back picks up where it left off: a retry
  /// still waits out its backoff, anything else drains now.
  void _onForegroundChanged() {
    if (_disposed) return;
    _timer?.cancel();
    _batteryAsked = null;
    if (!_inForeground) return;
    _held = false;
    _sparing = false;
    if (_pausedReason != null) {
      _retryAfter(_backoff ?? firstRetry);
    } else {
      schedule(Duration.zero);
    }
  }

  void _retryAfter(Duration wait) {
    _timer = Timer(wait, () {
      _pausedReason = null;
      unawaited(_drain());
    });
  }

  /// Ends a pause early: the user saw why and wants another go now.
  Future<void> retryNow() {
    _timer?.cancel();
    _pausedReason = null;
    _held = false;
    _notify();
    return _drain();
  }

  Future<void> _drain() async {
    if (_running || _disposed || !_inForeground) return;
    _running = true;
    _total = pending;
    if (_total > 0) {
      final l10n = weftPlatformL10n();
      _job = work?.begin(
        l10n.backgroundWorkIndexing,
        fraction: 0,
        doneText: l10n.backgroundWorkIndexed,
        link: 'weft://search',
        onStop: hold,
        stopLabel: l10n.commonPause,
      );
    }
    _notify();
    try {
      do {
        _again = false;
        await drainAll(
          onProgress: (remaining) {
            if (remaining > _total) _total = remaining;
            _job?.update(fraction: progress);
            _notify();
          },
        );
      } while (_again && _mayGoOn);
      _backoff = null;
      _pausedReason = null;
    } on Exception catch (e) {
      // Doubling, so a rate limit is honoured rather than argued with, and an
      // endpoint that is down for the night costs a request every half hour.
      final wait = _backoff = _backoff == null
          ? firstRetry
          : _backoff! * 2 > maxRetry
          ? maxRetry
          : _backoff! * 2;
      // Anything that is not an [EmbeddingException] — a 200 whose body is
      // not JSON, say — is the endpoint's doing as well.
      _pausedReason = e is _EndpointUnavailable ? e.reason : '$e';
      _timer?.cancel();
      if (!_disposed && _inForeground) _retryAfter(wait);
    } finally {
      // Not from a store that may be closed by now.
      final done = !_disposed && _pausedReason == null && pending == 0;
      _job?.end(done ? BackgroundWorkEnd.done : BackgroundWorkEnd.quiet);
      _job = null;
      _running = false;
      _notify();
    }
  }

  /// Embeds one batch. Returns how many vectors were written, so callers can
  /// loop until zero.
  ///
  /// A failure is held against the messages only when the endpoint answered
  /// and said something was wrong with *them* — and then only against the ones
  /// that still fail on their own. Everything else (no network, no model, a
  /// 401, a 429, a 5xx) throws [_EndpointUnavailable] and costs no attempts:
  /// counting those used to retire healthy messages for good after five bad
  /// minutes of Wi-Fi.
  Future<int> drainOnce({int batchSize = 32}) async {
    final batch = store.nextEmbeddingBatch(limit: batchSize);
    if (batch.isEmpty) return 0;

    try {
      return _save(
        batch,
        await provider.embed([for (final b in batch) b.body]),
      );
    } on EmbeddingException catch (e) {
      if (!_blamesMessages(e)) throw _EndpointUnavailable(_reason(e));
    }

    var wrote = 0;
    final rejected = <(int, String)>[];
    for (final item in batch) {
      try {
        wrote += _save([item], await provider.embed([item.body]));
      } on EmbeddingException catch (e) {
        if (!_blamesMessages(e)) throw _EndpointUnavailable(_reason(e));
        rejected.add((item.rowId, _reason(e)));
      }
    }
    // Several messages and not one of them accepted is a wrong model name,
    // not 32 poison messages — and blaming them would retire the whole
    // history in five quick rounds.
    if (wrote == 0 && batch.length > 1) {
      throw _EndpointUnavailable(rejected.first.$2);
    }
    for (final (rowId, reason) in rejected) {
      store.recordEmbeddingFailure(rowId, reason);
    }
    // A lone row that failed is still sinking — a nonzero return keeps the
    // drain going until it has sunk past the attempt limit.
    return wrote == 0 ? batch.length : wrote;
  }

  int _save(List<({int rowId, String body})> batch, List<Int8List> vectors) {
    // A provider swapped out mid-batch — a model change — must not file its
    // vectors under rows the new one has just re-queued.
    if (_disposed) return 0;
    for (var i = 0; i < batch.length; i++) {
      store.saveEmbedding(
        rowId: batch[i].rowId,
        vector: vectors[i],
        model: provider.modelId,
      );
    }
    return batch.length;
  }

  static bool _blamesMessages(EmbeddingException e) =>
      e.failure == EmbeddingFailure.other;

  static String _reason(EmbeddingException e) =>
      weftPlatformL10n().embeddingFailure(e) ?? e.message;

  /// Keeps draining until the queue is empty or progress stops.
  Future<void> drainAll({void Function(int remaining)? onProgress}) async {
    while (_mayGoOn) {
      if (await _sparesBattery()) return;
      final wrote = await drainOnce();
      // Disposed while the batch was out: the stores may be closed by now,
      // and `pending` would query a database that is gone.
      if (_disposed) return;
      onProgress?.call(pending);
      if (wrote == 0) return;
      // A breath between batches: on-device inference shares the UI isolate's
      // event loop, and a frame should get in between every 32 messages.
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
  }

  Future<bool> _sparesBattery() async {
    final asked = _batteryAsked;
    if (_inForeground || (asked != null && asked.elapsed < batteryEvery)) {
      return false;
    }
    _batteryAsked = Stopwatch()..start();
    final low = await batteryLow();
    // The app may be back, or this disposed, by now.
    if (low && !_inForeground) _sparing = true;
    return _sparing || _disposed;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    foreground?.removeListener(_onForegroundChanged);
    unawaited(_queued?.cancel());
    super.dispose();
  }
}

/// The endpoint, not a message, is why a batch failed.
class _EndpointUnavailable implements Exception {
  const _EndpointUnavailable(this.reason);
  final String reason;
}

/// The running backfill, rebuilt — and so restarted — whenever the embedding
/// provider changes: switching the on-device model on is enough to start
/// indexing, with no further button to find.
///
/// Something has to hold it for it to run at all: the app does from session
/// start, and the search screen listens to it for progress.
final embeddingBackfillProvider = Provider<EmbeddingBackfill?>((ref) {
  final provider = ref.watch(embeddingProviderProvider);
  if (provider == null) return null;
  final backfill = EmbeddingBackfill(
    store: ref.watch(storesProvider).search,
    provider: provider,
    foreground: ref.watch(appInForegroundProvider),
    work: ref.watch(backgroundWorkProvider),
  )..start();
  ref.onDispose(backfill.dispose);
  return backfill;
});
