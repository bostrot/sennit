import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_attachments/weft_attachments.dart' show ShrinkPlan;
import 'package:weft_domain/weft_domain.dart';

import 'ai_binding.dart';

/// How a picture is sized before a model reads it in the background: big
/// enough for the print on a poster or a ticket, smaller than what the
/// viewer's "read the text" sends, since nobody is waiting to zoom in.
/// Re-encoding drops the photo's metadata, where it was taken included.
const ShrinkPlan kImageReadPlan = ShrinkPlan(
  longestEdge: 1280,
  jpegQuality: 80,
  maxBytes: 800000,
);

/// A picture larger than this, as the network declared it, is not fetched to
/// be read: a phone photo is a few megabytes, and one far past that is a scan
/// or a raw file not worth the download and the decode in the background.
const int kImageReadMaxSourceBytes = 20 * 1000 * 1000;

/// How many of a conversation's pictures one prompt reads, newest first.
///
/// The ones being answered are the newest; a picture from twenty messages ago
/// is rarely what a reply is about, and each one is a model run.
const int kAiImagesPerPrompt = 2;

/// How long a prompt the user is watching waits for its pictures to be read.
/// Past this it goes without them; the reading carries on, and the next
/// prompt finds it done.
const Duration kImageReadWait = Duration(seconds: 20);

/// The longest a picture's reading may be in a transcript line.
const int kImageReadingChars = 600;

/// How many readings are kept for the session, newest used first.
const int kImageReadingsKept = 256;

/// Where a reading came from.
enum ImageReadingSource {
  /// The configured AI looked at the picture.
  vision,

  /// The text was read off it on this device, without any model.
  ocr,
}

/// An event a picture announces: a poster, an invitation, a ticket.
typedef ImageEvent = ({
  String title,
  DateTime start,
  bool hasTime,
  String? place,
  int? minutes,
});

/// What Sennit made of one picture.
class ImageReading {
  const ImageReading({required this.source, this.text, this.event});

  final ImageReadingSource source;

  /// What it shows and the words on it, for a prompt to read in place of the
  /// picture. Null when nothing was made out.
  final String? text;

  /// The event on it, when a vision model found one. On-device text has none
  /// of its own — the date detector reads that text.
  final ImageEvent? event;
}

/// What reads the text on a picture on this device, or says it cannot.
abstract interface class ImageTextRecognizer {
  /// The text on [bytes], line by line; null when there is none or this
  /// device cannot read it.
  Future<String?> recognize(Uint8List bytes);
}

/// The configured model that can see pictures.
typedef VisionEndpoint = ({String baseUrl, String model, String? apiKey});

/// The instructions a vision model is given with one picture from a chat.
///
/// One request for every feature: what the picture shows and says, for the
/// reply prompts, and the event on it, for the calendar — so a picture is
/// sent once and not once per feature. [sentAt] dates the picture, because a
/// poster says "Saturday 14 June" and leaves the year to whoever reads it.
String imageReadingInstruction(DateTime sentAt) {
  final day = sentAt.toLocal();
  final date =
      '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
  const weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  return 'This picture was sent in a chat on $date (${weekdays[day.weekday - 1]}). '
      'Output ONLY a JSON object, no commentary and no markdown:\n'
      '{"text": what the picture shows in one short sentence, then every '
      'word written on it, in its own language,\n'
      ' "event": null, or, when the picture announces something that happens '
      'at a date — a poster, an invitation, a ticket, an appointment card — '
      '{"title": what it is, at most eight words, in the language of the '
      'picture, "date": "YYYY-MM-DD", "time": "HH:MM" in 24 hours or null, '
      '"place": where or null, "minutes": how long or null}}\n'
      'Use only a date the picture shows; a year it leaves out is the next '
      'time that date comes after the day it was sent.';
}

/// The chat completion messages that ask a vision model to read one picture.
List<Map<String, Object?>> imageReadingRequest({
  required Uint8List bytes,
  required String mimeType,
  required DateTime sentAt,
}) => [
  {
    'role': 'user',
    'content': [
      {'type': 'text', 'text': imageReadingInstruction(sentAt)},
      {
        'type': 'image_url',
        'image_url': {'url': 'data:$mimeType;base64,${base64Encode(bytes)}'},
      },
    ],
  },
];

/// The reading in whatever a vision model answered, or null when it said
/// nothing usable. An event that does not hold together — no date, a date
/// that is not one, a title that is markup — is dropped on its own; the text
/// still stands.
ImageReading? parseImageReading(String content) {
  var text = content
      .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
      .trim();
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
  if (fence != null) text = fence[1]!.trim();
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  final Object? parsed;
  try {
    parsed = jsonDecode(text.substring(start, end + 1));
  } on FormatException {
    return null;
  }
  if (parsed is! Map) return null;
  final words = parsed['text'];
  final reading = words is String ? _clip(words) : null;
  final event = parsed['event'];
  final found = event is Map ? _event(event) : null;
  if (reading == null && found == null) return null;
  return ImageReading(
    source: ImageReadingSource.vision,
    text: reading,
    event: found,
  );
}

ImageEvent? _event(Map<Object?, Object?> json) {
  final title = json['title'];
  final date = json['date'];
  if (title is! String || date is! String) return null;
  final name = title.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (name.isEmpty ||
      name.length > 60 ||
      name.contains('<') ||
      name.contains('>') ||
      !RegExp(r'\p{L}', unicode: true).hasMatch(name)) {
    return null;
  }
  final day = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(date.trim());
  if (day == null) return null;
  final year = int.parse(day[1]!);
  final month = int.parse(day[2]!);
  final dayOfMonth = int.parse(day[3]!);
  if (month < 1 || month > 12 || dayOfMonth < 1 || dayOfMonth > 31) {
    return null;
  }
  var hour = 0;
  var minute = 0;
  var hasTime = false;
  final time = json['time'];
  if (time is String) {
    final at = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(time.trim());
    if (at != null) {
      final h = int.parse(at[1]!);
      final m = int.parse(at[2]!);
      if (h < 24 && m < 60) {
        hour = h;
        minute = m;
        hasTime = true;
      }
    }
  }
  final start = DateTime(year, month, dayOfMonth, hour, minute);
  // 31 February rolls over into March; a date that is not one is no event.
  if (start.month != month || start.day != dayOfMonth) return null;
  final place = json['place'];
  final minutes = json['minutes'];
  return (
    title: name,
    start: start,
    hasTime: hasTime,
    place:
        place is String &&
            place.trim().isNotEmpty &&
            place.length <= 80 &&
            !place.contains('<')
        ? place.trim()
        : null,
    minutes: minutes is num && minutes >= 5 && minutes <= 24 * 60
        ? minutes.round()
        : null,
  );
}

String? _clip(String text) {
  final words = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (words.isEmpty) return null;
  return words.length > kImageReadingChars
      ? '${words.substring(0, kImageReadingChars - 1)}…'
      : words;
}

/// Asks the vision model at [endpoint] to read one picture: what it shows,
/// what it says and the event on it. Null when there is no answer.
Future<ImageReading?> readImageWithModel({
  required VisionEndpoint endpoint,
  required Uint8List bytes,
  required String mimeType,
  required DateTime sentAt,
  LlmClient? client,
  Duration? timeout,
}) async {
  final base = endpoint.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  final url = Uri.parse('$base/chat/completions');
  final apiKey = endpoint.apiKey;
  final owned = client == null;
  final llm = client ?? openLlmClient();
  try {
    final answer = await llm.complete(
      LlmRequest(
        url: url,
        headers: {
          'Content-Type': 'application/json',
          if (apiKey != null && apiKey.isNotEmpty)
            'Authorization': 'Bearer $apiKey',
        },
        body: {
          'model': endpoint.model,
          'temperature': 0.1,
          'messages': imageReadingRequest(
            bytes: bytes,
            mimeType: mimeType,
            sentAt: sentAt,
          ),
        },
        maxTokens: 1024,
        retryMaxTokens: 2048,
        answered: (content) => parseImageReading(content) != null,
        timeout: timeout ?? llmResponseTimeout(base, LlmTask.imageRead),
        what: 'image reading',
        optional: noThinkingOptions(base),
      ),
    );
    final content = answer.ok ? answer.content : null;
    if (content == null) {
      debugPrint('weft: image reading: $url answered ${answer.status}');
      return null;
    }
    return parseImageReading(content);
  } on Object catch (error) {
    debugPrint('weft: image reading against $url failed: $error');
    return null;
  } finally {
    if (owned) llm.close();
  }
}

/// Reads the pictures in chats for the AI features, once each.
///
/// With a model that can see — Sennit AI's vision model, or the user's own
/// server when it says it can — the picture, scaled down, is sent to that
/// model and nowhere else: the same place the chat's text goes. Without one,
/// the text on it is read on this device when the device can; otherwise the
/// picture stays what it was, a `[photo]` line. Encrypted pictures are
/// decrypted here by [bytesOf] before anything looks at them.
///
/// One picture is read at a time: a local model takes a while for each, and
/// several at once would only make all of them late.
class ImageReader {
  ImageReader({
    required VisionEndpoint? Function() vision,
    required Future<Uint8List?> Function(WeftMessage message) bytesOf,
    required Future<({Uint8List bytes, String mimeType})?> Function(
      Uint8List bytes,
    )
    shrink,
    ImageTextRecognizer? recognizer,
    bool Function()? enabled,
    LlmClient? client,
  }) : _vision = vision,
       _bytesOf = bytesOf,
       _shrink = shrink,
       _recognizer = recognizer,
       _enabled = enabled ?? (() => true),
       _client = client;

  final VisionEndpoint? Function() _vision;
  final Future<Uint8List?> Function(WeftMessage message) _bytesOf;
  final Future<({Uint8List bytes, String mimeType})?> Function(Uint8List bytes)
  _shrink;
  final ImageTextRecognizer? _recognizer;
  final bool Function() _enabled;
  final LlmClient? _client;

  final LinkedHashMap<String, ImageReading?> _readings = LinkedHashMap();
  final Map<String, Future<ImageReading?>> _inFlight = {};
  Future<void> _queue = Future.value();

  /// Whether a picture can be read at all: the setting is on, and there is a
  /// model that sees or text recognition on this device.
  bool get available =>
      _enabled() && (_vision() != null || _recognizer != null);

  /// Whether pictures go to a model, rather than only being read here.
  bool get usesModel => _enabled() && _vision() != null;

  /// Whether [message] is a picture this reads.
  static bool readable(WeftMessage message) =>
      message.kind == MessageKind.image &&
      !message.redacted &&
      !message.undecryptable &&
      !message.playsAsGif &&
      (message.mediaSizeBytes ?? 0) <= kImageReadMaxSourceBytes;

  /// The reading of [message] already made, or null.
  ImageReading? cached(WeftMessage message) => _readings[message.eventId];

  /// [cached]'s text, the shape the transcript functions take.
  String? textOf(WeftMessage message) => cached(message)?.text;

  /// Reads [message] once, and gives every later caller the same answer.
  Future<ImageReading?> read(WeftMessage message) {
    if (!readable(message) || !available) return Future.value();
    if (_readings.containsKey(message.eventId)) {
      return Future.value(_readings[message.eventId]);
    }
    return _inFlight[message.eventId] ??= _enqueue(message);
  }

  /// [message] read on this device only, for a caller that may not send it to
  /// a model: its text, or a reading some feature already made. Not kept, so a
  /// later [read] still asks the model.
  Future<ImageReading?> readHere(WeftMessage message) {
    if (!readable(message) || !_enabled()) return Future.value();
    if (_readings[message.eventId] case final known?) {
      return Future.value(known);
    }
    final recognizer = _recognizer;
    if (recognizer == null) return Future.value();
    final done = Completer<ImageReading?>();
    _queue = _queue.then((_) async {
      ImageReading? reading;
      try {
        final raw = await _bytesOf(message);
        if (raw != null && raw.isNotEmpty) {
          reading = await _recognized(recognizer, raw);
        }
      } on Object catch (error) {
        debugPrint('weft: image reading: ${error.runtimeType}');
      }
      done.complete(reading);
    });
    return done.future;
  }

  Future<ImageReading?> _enqueue(WeftMessage message) {
    final done = Completer<ImageReading?>();
    _queue = _queue.then((_) async {
      ImageReading? reading;
      try {
        reading = await _readNow(message);
      } on Object catch (error) {
        debugPrint('weft: image reading: ${error.runtimeType}');
      }
      _keep(message.eventId, reading);
      // The future removed is the one [done] completes.
      unawaited(_inFlight.remove(message.eventId));
      done.complete(reading);
    });
    return done.future;
  }

  Future<ImageReading?> _readNow(WeftMessage message) async {
    final raw = await _bytesOf(message);
    if (raw == null || raw.isEmpty) return null;
    final vision = _enabled() ? _vision() : null;
    if (vision != null) {
      final shrunk = await _shrink(raw);
      if (shrunk != null) {
        final reading = await readImageWithModel(
          endpoint: vision,
          bytes: shrunk.bytes,
          mimeType: shrunk.mimeType,
          sentAt: message.timestamp,
          client: _client,
        );
        if (reading != null) return reading;
      }
    }
    final recognizer = _recognizer;
    return recognizer == null ? null : _recognized(recognizer, raw);
  }

  Future<ImageReading?> _recognized(
    ImageTextRecognizer recognizer,
    Uint8List raw,
  ) async {
    final text = await recognizer.recognize(raw);
    final words = text == null ? null : _clip(text);
    return words == null
        ? null
        : ImageReading(source: ImageReadingSource.ocr, text: words);
  }

  void _keep(String eventId, ImageReading? reading) {
    _readings.remove(eventId);
    _readings[eventId] = reading;
    while (_readings.length > kImageReadingsKept) {
      _readings.remove(_readings.keys.first);
    }
  }

  /// Reads the newest [max] pictures of [messages] that are not read yet,
  /// waiting at most [wait] for them.
  ///
  /// For a prompt about to be written: what is read by then is in its
  /// transcript through [textOf], and what is not carries on in the
  /// background for the next one.
  Future<void> readRecent(
    Iterable<WeftMessage> messages, {
    int max = kAiImagesPerPrompt,
    Duration? wait,
  }) async {
    if (!available) return;
    final pictures = messages.where(readable).toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final reads = [for (final m in pictures.take(max)) read(m)];
    if (reads.isEmpty) return;
    final all = Future.wait(reads);
    if (wait == null) {
      await all;
      return;
    }
    await all.timeout(wait, onTimeout: () => const []);
  }

  /// Forgets every reading. For sign-out, and tests.
  void clear() {
    _readings.clear();
    _inFlight.clear();
  }
}
