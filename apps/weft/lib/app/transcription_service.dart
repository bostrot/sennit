import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart' show MatrixNotificationSession;
import 'package:weft_store/weft_store.dart'
    show SettingsStore, StoredTranscript, TranscriptStore, WeftSettings;
import 'package:weft_transcribe/weft_transcribe.dart';

import '../services/ai/voice_transcripts.dart';
import 'search_providers.dart';
import 'session_providers.dart';
import 'stores.dart';

/// The networks whose voice messages are never transcribed.
Set<String> transcriptionExcludedNetworks(SettingsStore settings) {
  final raw = settings.getString(WeftSettings.transcriptionExcludedNetworks);
  if (raw == null || raw.isEmpty) return const {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) return {...decoded.whereType<String>()};
  } on FormatException {
    // A hand-edited value: nothing excluded rather than a crash.
  }
  return const {};
}

/// Stores [networks] as the ones never transcribed.
void setTranscriptionExcludedNetworks(
  SettingsStore settings,
  Set<String> networks,
) {
  if (networks.isEmpty) {
    settings.remove(WeftSettings.transcriptionExcludedNetworks);
  } else {
    settings.setString(
      WeftSettings.transcriptionExcludedNetworks,
      jsonEncode(networks.toList()..sort()),
    );
  }
}

/// How old a voice message may be for its arrival to transcribe it: the
/// first sync after signing in delivers history through the same stream, and
/// that must not turn into a paid batch job nobody asked for.
const Duration kAutoTranscribeWindow = Duration(hours: 24);

/// How long a failure that might pass — offline, rate limited, a server
/// error — keeps a voice message from being tried again by itself.
const Duration kTranscribeRetryAfter = Duration(minutes: 2);

/// Why a voice message could not be transcribed, kept for its bubble.
class TranscriptionFailure {
  const TranscriptionFailure({
    required this.message,
    required this.at,
    this.retryable = false,
    this.unsupportedLanguage,
    this.needsSetup = false,
  });

  final String message;
  final DateTime at;
  final bool retryable;

  /// The language no on-device model here transcribes, when that was why:
  /// the bubble says so in the reader's language rather than [message].
  final String? unsupportedLanguage;

  /// Nothing could transcribe it: no model downloaded, no endpoint set up.
  /// The bubble offers to set that up instead of a retry.
  final bool needsSetup;
}

/// Transcribes voice messages and remembers the result.
///
/// Three ways in: a tap on a bubble, a voice message arriving or shown while
/// "transcribe automatically" is on, and an AI feature about to answer a
/// conversation whose newest messages include a voice note. All three share
/// one queue, one record of what is running and one record of what failed,
/// so a clip is never sent twice at once and a failure is shown, not lost.
///
/// Transcripts are written into the search index — that is what makes a voice
/// note findable by its spoken words — and kept in a per-session cache the
/// chat view reads for display.
class TranscriptionService implements VoiceTranscripts {
  TranscriptionService(this._ref, {TranscriptStore? transcripts})
    : _transcripts = transcripts;

  final Ref _ref;

  /// Where finished transcripts are kept, or null while the stores are still
  /// opening.
  ///
  /// Handed in by the provider rather than looked up in [cached]. `cached` runs
  /// once per bubble per frame, and a `ref.watch` outside a provider's build is
  /// never deduplicated: each call left one more subscription on the stores
  /// behind, and every rebuild of a chat then walked all of them.
  final TranscriptStore? _transcripts;

  /// eventId → transcript, for bubbles already on screen.
  final Map<String, Transcript> _cache = {};

  /// Events being transcribed right now, so a rebuild, an AI feature or the
  /// arrival hook joins the running job instead of starting a second one.
  final Map<String, Future<Transcript?>> _running = {};

  /// Events that failed, and why. Shown on the bubble with a retry; tried
  /// again by themselves only when the failure could pass.
  final Map<String, TranscriptionFailure> _failed = {};

  /// The session cache, then the database: a transcription done last week is
  /// work already paid for, and it survives restarts now.
  Transcript? cached(String eventId, {String? roomId}) {
    final hot = _cache[eventId];
    if (hot != null) return hot;
    if (roomId == null) return null;

    final stored = _transcripts?.byEvent(eventId, roomId);
    if (stored == null) return null;
    return _cache[eventId] = Transcript(
      text: stored.text,
      provider: stored.provider,
      language: stored.language,
    );
  }

  @override
  String? textOf(WeftMessage message) {
    final own = message.transcript;
    if (own != null && own.trim().isNotEmpty) return own;
    if (!message.canTranscribe) return null;
    final text = cached(message.eventId, roomId: message.roomId)?.text;
    return text == null || text.trim().isEmpty ? null : text;
  }

  /// Why [eventId] could not be transcribed, or null.
  TranscriptionFailure? failure(String eventId) => _failed[eventId];

  /// Drops what went wrong with [eventId], once whatever caused it — no
  /// model, no endpoint — has been set up, so its bubble offers to
  /// transcribe again.
  void forgetFailure(String eventId) {
    if (_failed.remove(eventId) != null) _changed();
  }

  /// Whether [eventId] is being transcribed right now.
  bool isTranscribing(String eventId) => _running.containsKey(eventId);

  /// Whether any provider — on-device or endpoint — is usable right now.
  Future<bool> get isConfigured async =>
      await _ref.read(transcriptionProviderProvider.future) != null;

  /// Whether [message]'s network may have its voice messages transcribed.
  ///
  /// Read from the bootstrap gate, not storesProvider: a chat view can page
  /// while the stores are still opening (or, in a widget test, never open at
  /// all), and reading the erroring provider reports a StateError to the zone
  /// that no try/catch here can intercept. No stores means no.
  bool allows(WeftMessage message) {
    final settings = _settingsOrNull();
    if (settings == null) return false;
    return !transcriptionExcludedNetworks(
      settings,
    ).contains(message.network.id);
  }

  /// Whether the user keeps [message]'s network away from transcription —
  /// for the UI, which offers no Transcribe action there. Unlike [allows],
  /// stores still opening exclude nothing: the tap itself checks again.
  bool excludes(WeftMessage message) {
    final settings = _settingsOrNull();
    return settings != null &&
        transcriptionExcludedNetworks(settings).contains(message.network.id);
  }

  SettingsStore? _settingsOrNull() =>
      _ref.read(storesBootstrapProvider).value?.settings;

  bool get _autoOn =>
      _settingsOrNull()?.getBool(WeftSettings.transcriptionAutoRun) ?? false;

  /// One transcription at a time. whisper.cpp saturates the big cores on
  /// its own; two jobs at once are both slower than the same two run back
  /// to back — and the auto pass plus a manual tap was exactly that.
  Future<void> _jobQueue = Future<void>.value();

  /// Downloads, decrypts and transcribes one voice message, for a tap.
  ///
  /// [languageOverride] backs the "re-transcribe in the right language" action:
  /// auto-detection sometimes picks wrong on short clips, and the fix is a
  /// context action, not a settings hunt.
  ///
  /// Throws what went wrong, after recording it for the bubble.
  Future<Transcript> transcribe(
    WeftMessage message, {
    String? languageOverride,
  }) async {
    if (excludes(message)) {
      throw const TranscriptionException(
        'Voice messages from this network are not transcribed.',
      );
    }
    final running = _running[message.eventId];
    if (running != null && languageOverride == null) {
      final done = await running;
      if (done != null) return done;
    }
    _failed.remove(message.eventId);
    final job = _queued(message, languageOverride: languageOverride);
    _running[message.eventId] = job.then<Transcript?>(
      (t) => t,
      onError: (Object _) => null,
    );
    _changed();
    try {
      return await job;
    } finally {
      unawaited(_running.remove(message.eventId));
      _changed();
    }
  }

  Future<Transcript> _queued(WeftMessage message, {String? languageOverride}) {
    final job = _jobQueue.then(
      (_) => _transcribeNow(message, languageOverride: languageOverride),
    );
    _jobQueue = job.then((_) {}, onError: (_) {});
    return job.then(
      (transcript) {
        _failed.remove(message.eventId);
        return transcript;
      },
      onError: (Object error, StackTrace stack) {
        _failed[message.eventId] = TranscriptionFailure(
          message: _describe(error),
          at: DateTime.now(),
          retryable: error is! TranscriptionException || error.retryable,
          unsupportedLanguage: error is UnsupportedTranscriptionLanguage
              ? error.language
              : null,
          needsSetup: error is TranscriptionNotSetUp,
        );
        debugPrint(
          'weft: transcription failed for ${message.eventId}: '
          '${_describe(error)}',
        );
        Error.throwWithStackTrace(error, stack);
      },
    );
  }

  static String _describe(Object error) =>
      error is TranscriptionException ? error.message : error.toString();

  Future<Transcript> _transcribeNow(
    WeftMessage message, {
    String? languageOverride,
  }) async {
    final provider = await _ref.read(transcriptionProviderProvider.future);
    if (provider == null) {
      throw const TranscriptionNotSetUp(
        'No transcription set up yet. Either download a Whisper model under '
        'Settings → Endpoints → Local models and switch it on for voice, or '
        'configure an endpoint.',
      );
    }

    final file = await _ref.read(voiceAudioProvider)(message);

    final transcript = await provider.transcribe(
      TranscriptionRequest(
        audio: file.bytes,
        filename: file.name.isEmpty ? 'voice.ogg' : file.name,
        mimeType: file.mimeType,
        languageHint:
            languageOverride ??
            _settingsOrNull()?.getString(WeftSettings.transcriptionLanguage),
      ),
    );

    remember(message, transcript);
    return transcript;
  }

  /// Keeps [transcript] for [message]: in the session cache, the database
  /// and the search index.
  @visibleForTesting
  void remember(WeftMessage message, Transcript transcript) {
    _cache[message.eventId] = transcript;

    // Persisted, then indexed: the row is the transcript's home across
    // restarts, and the index copy is what makes the spoken words findable —
    // by keyword through FTS, and by meaning once the embedding queue drains.
    if (transcript.isEmpty) return;
    final stores = _ref.read(storesBootstrapProvider).value;
    if (stores == null) return;
    stores.transcripts.save(
      StoredTranscript(
        eventId: message.eventId,
        roomId: message.roomId,
        text: transcript.text,
        provider: transcript.provider,
        language: transcript.language,
      ),
    );
    stores.search.indexMessage(
      message.copyWith(transcript: transcript.text),
      chatId: message.roomId,
      chatTitle: message.senderName,
    );
  }

  /// Open chat views redraw the bubbles: a transcript landed, a job started
  /// or one failed.
  void _changed() {
    try {
      _ref.read(transcriptRevisionProvider.notifier).bump();
    } on Object {
      // Disposed with its container; nobody is looking.
    }
  }

  /// Whether [message] still wants a transcript that nobody asked for by
  /// tapping: a clip without one, not running, and not failed — or failed in
  /// a way that may have passed by now.
  bool _wanted(WeftMessage message) {
    if (!message.canTranscribe || message.undecryptable) return false;
    if ((message.transcript ?? '').trim().isNotEmpty) return false;
    if (cached(message.eventId, roomId: message.roomId) != null) return false;
    if (_running.containsKey(message.eventId)) return false;
    final failed = _failed[message.eventId];
    if (failed != null &&
        (!failed.retryable ||
            DateTime.now().difference(failed.at) < kTranscribeRetryAfter)) {
      return false;
    }
    return allows(message);
  }

  /// Starts [message]'s transcription in the background, or joins the one
  /// running. Completes with null on failure, which is recorded.
  Future<Transcript?> _background(WeftMessage message) {
    final running = _running[message.eventId];
    if (running != null) return running;
    final job = _queued(
      message,
    ).then<Transcript?>((t) => t, onError: (Object _) => null);
    _running[message.eventId] = job;
    _changed();
    return job.whenComplete(() {
      unawaited(_running.remove(message.eventId));
      _changed();
    });
  }

  /// Transcribes recent untranscribed voice messages, when the user opted in.
  ///
  /// Capped to the newest few per call: auto-transcribe exists for incoming
  /// messages, and paging deep into history must not turn into a paid batch
  /// job the user never asked for.
  Future<void> autoTranscribe(
    List<WeftMessage> visible, {
    int cap = 5,
    void Function()? onEach,
  }) async {
    if (!_autoOn) return;
    if (await _ref.read(transcriptionProviderProvider.future) == null) return;

    final candidates = visible.where(_wanted).take(cap).toList();
    for (final message in candidates) {
      final done = await _background(message);
      if (done != null) onEach?.call();
    }
  }

  /// A message has arrived: with "transcribe automatically" on, a voice
  /// message from someone else is transcribed now — whether or not its chat
  /// is open, in the foreground or in the process that posts notifications.
  Future<void> onArrival(WeftMessage message) async {
    if (message.isOwn || !_autoOn || !_wanted(message)) return;
    if (DateTime.now().difference(message.timestamp) > kAutoTranscribeWindow) {
      return;
    }
    if (await _ref.read(transcriptionProviderProvider.future) == null) return;
    await _background(message);
  }

  @override
  Future<void> transcribeRecent(
    Iterable<WeftMessage> messages, {
    int max = kAiVoicesPerPrompt,
    Duration? wait,
  }) async {
    final newest = messages.toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final window = newest.take(kAiVoiceWindow);
    final voices = window
        .where((m) => m.canTranscribe && (m.transcript ?? '').trim().isEmpty)
        .where((m) => cached(m.eventId, roomId: m.roomId) == null)
        .where(allows)
        .toList();
    if (voices.isEmpty) return;
    // Transcription switched off, or nothing set up: no audio leaves.
    if (await _ref.read(transcriptionProviderProvider.future) == null) return;

    final jobs = <Future<Transcript?>>[
      for (final m in voices.take(max))
        if (_running[m.eventId] case final running?)
          running
        else if (_wanted(m))
          _background(m),
    ];
    if (jobs.isEmpty) return;
    final all = Future.wait(jobs);
    if (wait == null) {
      await all;
    } else {
      await all.timeout(wait, onTimeout: () => const []);
    }
  }
}

/// A voice message's audio, ready to send to a transcription model.
typedef VoiceAudio = ({Uint8List bytes, String name, String mimeType});

/// Fetches a voice message's audio: downloaded, and decrypted on this device
/// for an encrypted chat, before anything leaves it.
final voiceAudioProvider = Provider<Future<VoiceAudio> Function(WeftMessage)>(
  (ref) => (message) async {
    final client = ref.read(matrixSessionProvider).client;
    final room = client.getRoomById(message.roomId);
    final event = room == null
        ? null
        : await room.getEventById(message.eventId);
    if (event == null) {
      throw const TranscriptionException('That message is no longer available');
    }
    // Handles both encrypted and plain attachments.
    final file = await event.downloadAndDecryptAttachment();
    return (
      bytes: Uint8List.fromList(file.bytes),
      name: file.name,
      mimeType: file.mimeType,
    );
  },
);

final transcriptionServiceProvider = Provider<TranscriptionService>(
  (ref) =>
      TranscriptionService(ref, transcripts: storesOrNull(ref)?.transcripts),
);

/// Bumped when a transcript lands so open chat views refresh.
class TranscriptRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final transcriptRevisionProvider = NotifierProvider<TranscriptRevision, int>(
  TranscriptRevision.new,
);

/// Re-exported here so the chat view has one import for voice features.
sdk.Client clientOf(Ref ref) => ref.read(matrixSessionProvider).client;

/// Transcribes voice messages as they arrive, when the user switched that on.
///
/// Subscribed to the same stream notifications and auto-replies decide on, so
/// it runs wherever they do: in front, and in the process that posts the
/// notifications in the background. Null in builds without a session.
final transcriptionOnArrivalProvider = Provider<TranscriptionOnArrival?>((ref) {
  if (kNoMatrix) return null;
  final session = ref.watch(matrixSessionProvider);
  if (!session.isInitialized) return null;
  final arrival = TranscriptionOnArrival(
    incoming: MatrixNotificationSession.forClient(
      session.client,
    ).incomingMessages,
    service: () => ref.read(transcriptionServiceProvider),
  );
  ref.onDispose(() => unawaited(arrival.dispose()));
  return arrival;
});

/// Hands each arriving message to [TranscriptionService.onArrival].
class TranscriptionOnArrival {
  TranscriptionOnArrival({
    required Stream<WeftMessage> incoming,
    required TranscriptionService Function() service,
  }) : _incoming = incoming,
       _service = service;

  final Stream<WeftMessage> _incoming;
  final TranscriptionService Function() _service;
  StreamSubscription<WeftMessage>? _sub;

  /// Starts listening. Idempotent.
  void start() {
    _sub ??= _incoming.listen(
      (message) {
        if (!message.canTranscribe) return;
        unawaited(
          _service().onArrival(message).catchError((Object error) {
            debugPrint('weft: transcribe on arrival failed: $error');
          }),
        );
      },
      onError: (Object error) =>
          debugPrint('weft: transcribe on arrival stream failed: $error'),
    );
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
  }
}
