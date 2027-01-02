import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_search/weft_search.dart';
import 'package:weft_sms/weft_sms.dart' show isSmsRoomId;
import 'package:weft_store/weft_store.dart';

import '../../app/ai_features.dart';
import '../../app/auto_reply_providers.dart';
import '../../app/hot_path.dart';
import '../../app/image_reader_providers.dart';
import '../../app/person_memory_providers.dart' show aiMemoryForPromptProvider;
import '../../app/providers.dart' show chatRepositoryProvider;
import '../../app/search_providers.dart';
import '../../app/stores.dart';
import '../../app/transcription_service.dart';
import '../ai/event_title.dart';
import '../ai/image_reading.dart';
import '../ai/person_memory.dart' show AiMemory;
import '../ai/voice_transcripts.dart';
import 'event_detector.dart';

/// Decides which messages deserve an "add to calendar" chip.
///
/// Two stages. The rule detector finds a concrete date, and it alone admits
/// the confident shapes — a time of day, or an intent word like "Termin".
/// The ambiguous shape — a date with neither — is referred to the small local
/// model when one is installed: the message is embedded and compared against
/// prototype appointment sentences, so "dinner next friday 8pm" and "das
/// Paket kam am 12.05." land on different sides of the same line. No model,
/// no referral — the rules alone still carry the common cases.
///
/// A picture — a poster, an invitation, a ticket — is read by the configured
/// AI when it can see ([ImageReader]), which names the event outright; else
/// its text is read on this device and goes through the rules like a
/// message. A chat or network the user keeps from AI is only looked at on this
/// device, and a text message is never sent to Sennit AI. Either way the chip
/// only offers: nothing is saved until the
/// user confirms the sheet.
class AgendaService {
  AgendaService(this._ref);

  final Ref _ref;

  /// Per-session verdicts, so scrolling past a bubble twice detects once.
  final Map<String, AgendaCandidate?> _verdicts = {};

  /// Detections still waiting on the model, so a second bubble for the same
  /// message — rebuilt while the first was asking — gets the same answer
  /// rather than a "no" it would never hear the end of.
  final Map<String, Future<AgendaCandidate?>> _inFlight = {};

  /// Prototype vectors, embedded once per provider generation — as one
  /// future, so a screenful of bubbles asking at once embeds them once.
  Future<List<Int8List>>? _prototypes;
  EmbeddingProvider? _prototypeProvider;

  static const _prototypeSentences = [
    'let us meet on friday at three',
    'your appointment is scheduled for next week',
    'the deadline for the project is on monday',
    'we are visiting grandma on sunday afternoon',
    'the flight leaves tomorrow morning',
    'wir treffen uns am dienstag um vier',
    'dein termin ist nächste woche beim arzt',
    'die abgabe ist spätestens am freitag',
    'nos vemos el viernes por la tarde',
    'tu cita con el médico es la próxima semana',
    'on se retrouve jeudi pour le dîner',
    'a reunião é na segunda-feira de manhã',
    'हम शुक्रवार को मिलेंगे',
    'موعدنا يوم الخميس في المساء',
    '我们周五下午见面',
  ];

  bool get enabled =>
      storesOrNull(
        _ref,
      )?.settings.getBool(WeftSettings.agendaDetect, fallback: true) ??
      false;

  /// The cached verdict, when one exists. Null means "no event"; absence
  /// means "not looked yet" — ask [detect].
  AgendaCandidate? cached(String eventId) => _verdicts[eventId];

  bool hasVerdict(String eventId) => _verdicts.containsKey(eventId);

  /// How many put away offers are remembered, the oldest forgotten first: by
  /// then its date is past.
  static const int _maxPutAway = 200;

  /// Whether the offer for this message was answered, with "not now" or by
  /// adding it, and is a chip from then on rather than a card.
  bool isPutAway(String eventId) => _putAway.contains(eventId);

  late final List<String> _putAway = switch (storesOrNull(
    _ref,
  )?.settings.getJson(WeftSettings.calendarOffersPutAway)?['ids']) {
    final List<Object?> ids => ids.whereType<String>().toList(),
    _ => [],
  };

  void putAway(String eventId) {
    if (_putAway.contains(eventId)) return;
    _putAway.add(eventId);
    if (_putAway.length > _maxPutAway) _putAway.removeAt(0);
    storesOrNull(
      _ref,
    )?.settings.setJson(WeftSettings.calendarOffersPutAway, {'ids': _putAway});
  }

  /// Whether a message newer than [message] in [conversation], newest first,
  /// names the same day. Only the last of them is worth a card.
  bool isRepeatedIn(WeftMessage message, Iterable<WeftMessage> conversation) {
    final day = _verdicts[message.eventId]?.start;
    if (day == null) return false;
    for (final other in conversation) {
      if (other.eventId == message.eventId) return false;
      final start = _verdicts[other.eventId]?.start;
      if (start != null &&
          start.year == day.year &&
          start.month == day.month &&
          start.day == day.day) {
        return true;
      }
    }
    return false;
  }

  /// Examines [message] once, remembering the answer.
  Future<AgendaCandidate?> detect(WeftMessage message) async {
    if (!enabled) return null;
    if (_verdicts.containsKey(message.eventId)) {
      return _verdicts[message.eventId];
    }
    // A voice note is looked at once its words are known, not before: a
    // verdict on no words would stand after the transcript arrived.
    if (message.canTranscribe && (message.transcript ?? '').trim().isEmpty) {
      return null;
    }
    final pending = _inFlight[message.eventId];
    if (pending != null) return pending;

    final verdict = _examine(message);
    _inFlight[message.eventId] = verdict;
    try {
      return _verdicts[message.eventId] = await verdict;
    } finally {
      // Already awaited above; this only lets go of it.
      unawaited(_inFlight.remove(message.eventId));
    }
  }

  /// What the model said about each message already asked for, so a second
  /// tap on the same chip opens the sheet at once.
  final Map<String, EventDetails> _details = {};

  /// Whether a model is configured to name events. Without one the sheet
  /// opens with the rule-made title and nothing to wait for.
  bool get suggests =>
      _ref.read(autoReplyEndpointProvider) != null &&
      !_ref.read(aiFeatureSwitchedOffProvider(AiFeatureSwitch.calendarEvents));

  /// Whether nothing of this room may be sent to the AI set up: its chat or
  /// network is kept from AI, or it holds text messages (SMS or MMS) and the
  /// AI is Sennit AI. A model of the user's own may have those.
  bool _keepHere(String roomId, ChatNetwork network) {
    final settings = storesOrNull(_ref)?.settings;
    if (settings == null) return true;
    if ((network == ChatNetwork.sms || isSmsRoomId(roomId)) &&
        aiIsSennitAi(_ref, settings)) {
      return true;
    }
    var ids = <String>{roomId};
    var serviceChats = const <String>{};
    try {
      final repository = _ref.read(chatRepositoryProvider);
      final chat = repository.chatForRoom(roomId);
      ids = {roomId, ?chat?.id, ...?chat?.roomIds};
      serviceChats = repository.serviceChatIds;
    } on Object {
      // No repository — a widget test, or a session still starting.
    }
    return keptFromAi(settings, serviceChats)(ids, network.id);
  }

  /// What to call [candidate] in a calendar.
  Future<String> titleFor(
    WeftMessage message,
    AgendaCandidate candidate, {
    Iterable<WeftMessage> conversation = const [],
  }) async =>
      (await detailsFor(message, candidate, conversation: conversation)).title;

  /// What to call [candidate] in a calendar, and where and for how long when
  /// the conversation says so.
  ///
  /// The configured LLM names it when there is one, from [conversation] around
  /// [message] — both sides of it, see [eventTitleTranscript] — rather than
  /// from the one message with the date, which is usually "friday at 7?" and
  /// names nothing. Without a model, when it fails, or when all it says is
  /// "Meeting", the rule-made [AgendaCandidate.title] stands. Asked only here
  /// — on the tap, not at detection — so a message leaves the device because
  /// its chip was used, never merely because it was scrolled past. Nothing
  /// from the user's calendar is ever part of the prompt.
  Future<EventDetails> detailsFor(
    WeftMessage message,
    AgendaCandidate candidate, {
    Iterable<WeftMessage> conversation = const [],
  }) async {
    final known = _details[message.eventId];
    if (known != null) return known;
    final rules = (title: candidate.title, place: null, minutes: null);
    final endpoint = _ref.read(autoReplyEndpointProvider);
    if (endpoint == null) return rules;
    if (_ref.read(
      aiFeatureSwitchedOffProvider(AiFeatureSwitch.calendarEvents),
    )) {
      return rules;
    }
    if (_keepHere(message.roomId, message.network)) return rules;

    // A merged chat may hold messages that stay here next to ones that go.
    final sendable = [
      for (final other in conversation)
        if (!_keepHere(other.roomId, other.network)) other,
    ];

    // Voice notes around it by their words, the stored ones included.
    final voices = _voicesOrNull();
    final heard = withTranscripts(sendable, voices?.textOf);
    final trigger = withTranscripts([message], voices?.textOf).first;
    final suggested = await suggestEventDetails(
      baseUrl: endpoint.baseUrl,
      model: endpoint.model,
      apiKey: endpoint.apiKey,
      transcript: eventTitleTranscript(
        trigger,
        heard,
        maxChars: endpoint.budget
            .forFeature(AiFeature.eventTitle)
            .transcriptChars,
        seen: _readerOrNull()?.textOf,
      ),
      budget: endpoint.budget,
      memory: _memoryFor(message, sendable),
      promptTemplate: endpoint.prompts[AiPrompt.calendarEvent],
    );
    if (suggested == null) return rules;
    return _details[message.eventId] = (
      title: chooseEventTitle(
        model: suggested.title,
        fallback: candidate.title,
        message: messageWords(trigger) ?? message.body,
      ),
      place: suggested.place,
      minutes: suggested.minutes,
    );
  }

  /// What the title prompt is told about [message]'s chat and its people, or
  /// null — off, nothing noted, or no chat to look it up for.
  AiMemory? _memoryFor(
    WeftMessage message,
    Iterable<WeftMessage> conversation,
  ) {
    try {
      final chat = _ref
          .read(chatRepositoryProvider)
          .chatForRoom(message.roomId);
      // Notes are about the people, whichever of their rooms taught them.
      if (chat == null ||
          chat.sources.any((s) => _keepHere(s.roomId, s.network))) {
        return null;
      }
      return _ref.read(aiMemoryForPromptProvider)(chat, [
        ...conversation,
        message,
      ]);
    } on Object {
      // No repository — a widget test, or a session still starting.
      return null;
    }
  }

  VoiceTranscripts? _voicesOrNull() {
    try {
      return _ref.read(transcriptionServiceProvider);
    } on Object {
      // No stores or session — a widget test, or a session starting.
      return null;
    }
  }

  ImageReader? _readerOrNull() {
    try {
      return _ref.read(imageReaderProvider);
    } on Object {
      // No stores or repository — a widget test, or a session starting.
      return null;
    }
  }

  /// What a picture announces, when it announces anything.
  ///
  /// Only pictures from the last [kAgendaImageWindow]: an old poster is for
  /// something long past, and reading a whole history of photos while
  /// scrolling it would keep a local model busy for nothing.
  Future<AgendaCandidate?> _examineImage(WeftMessage message) async {
    final reader = _readerOrNull();
    if (reader == null || !reader.available || !ImageReader.readable(message)) {
      return null;
    }
    if (DateTime.now().difference(message.timestamp) > kAgendaImageWindow) {
      return null;
    }
    final reading = _keepHere(message.roomId, message.network)
        ? await reader.readHere(message)
        : await reader.read(message);
    if (reading == null) return null;
    final event = reading.event;
    final AgendaCandidate? candidate;
    if (event != null) {
      candidate = AgendaCandidate(
        start: event.start,
        hasTime: event.hasTime,
        keywordMatched: true,
        title: event.title,
      );
      // Named by the model that saw it: the sheet opens with this at once,
      // and the picture is not sent a second time for a title.
      _details[message.eventId] = (
        title: event.title,
        place: event.place,
        minutes: event.minutes,
      );
    } else if (reading.source == ImageReadingSource.ocr &&
        reading.text != null) {
      // Text read on the device: the rules, as for a message — and only the
      // confident shapes, since nothing else looked at the picture.
      final found = detectAgendaEvent(reading.text!, now: message.timestamp);
      candidate = found != null && (found.keywordMatched || found.hasTime)
          ? found
          : null;
    } else {
      // A model that saw it and found no event is believed.
      candidate = null;
    }
    if (candidate == null || _isPast(candidate)) return null;
    return candidate;
  }

  static bool _isPast(AgendaCandidate candidate) => candidate.start.isBefore(
    DateTime.now().subtract(const Duration(hours: 1)),
  );

  Future<AgendaCandidate?> _examine(WeftMessage message) async {
    if (message.redacted) return null;
    if (message.kind == MessageKind.image) return _examineImage(message);
    // A voice note by its transcript, the way a text is by its body.
    final words = message.canTranscribe ? message.transcript : message.body;
    if (words == null ||
        (message.kind != MessageKind.text && !message.canTranscribe)) {
      return null;
    }

    // "am Donnerstag" is counted from the day it was said, not the day the
    // chat is opened.
    final candidate = HotPath.measure(
      'agenda.detect',
      () => detectAgendaEvent(words, now: message.timestamp),
    );
    if (candidate == null) return null;

    final now = DateTime.now();

    // A calendar adds what is ahead; "born on 12.05.1990" stays a sentence.
    if (candidate.start.isBefore(now.subtract(const Duration(hours: 1)))) {
      return null;
    }

    // Confident on rules alone.
    if (candidate.keywordMatched || candidate.hasTime) return candidate;

    // Date, no time, no intent word: only the model may admit it.
    if (_keepHere(message.roomId, message.network)) return null;
    final provider = _ref.read(embeddingProviderProvider);
    // Not Sennit AI's: measured on invented sentences, its model puts "the
    // package came on Friday" as close to an appointment as "dinner on
    // Friday", so it would add chips that are wrong, one request each.
    if (provider == null || provider.modelId == SennitAi.embedModel) {
      return null;
    }

    try {
      final prototypes = await _prototypesFor(provider);
      final embedded = await provider.embed([words]);
      final vector = embedded.first;
      var best = -1.0;
      for (final prototype in prototypes) {
        final score = quantizedSimilarity(vector, prototype);
        if (score > best) best = score;
      }
      return best >= 0.45 ? candidate : null;
    } on Object {
      // The model being unavailable — not installed, offline, a server that
      // answered with something else — is not a reason to break chat
      // rendering. Nor to keep the failure: the next message asks afresh.
      _prototypes = null;
      return null;
    }
  }

  Future<List<Int8List>> _prototypesFor(EmbeddingProvider provider) {
    if (_prototypes case final known?
        when identical(_prototypeProvider, provider)) {
      return known;
    }
    _prototypeProvider = provider;
    return _prototypes = provider.embed(_prototypeSentences);
  }
}

/// How old a picture may be for its event to be looked for.
const Duration kAgendaImageWindow = Duration(days: 14);

final agendaServiceProvider = Provider<AgendaService>(AgendaService.new);
