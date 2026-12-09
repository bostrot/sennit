import 'package:weft_domain/weft_domain.dart';

/// How many of a conversation's voice messages one prompt transcribes,
/// newest first. The ones being answered are the newest.
const int kAiVoicesPerPrompt = 2;

/// How many of the newest messages are looked at for a voice message to
/// transcribe before a prompt: a voice note further back than that is not
/// what is being answered, and transcribing it would be paid work nobody
/// waits on.
const int kAiVoiceWindow = 6;

/// How long a prompt waits for its voice messages to be transcribed. Past
/// this it goes without them; the transcription carries on, and the next
/// prompt finds it done.
const Duration kVoiceTranscribeWait = Duration(seconds: 20);

/// What the AI features need from transcription: the words of a voice
/// message already transcribed, and a way to have the newest ones
/// transcribed before a prompt is written.
///
/// The app's `TranscriptionService` is the one implementation; the AI
/// services take this so they can be tested without it.
abstract interface class VoiceTranscripts {
  /// The transcript of [message] — on the message, from this session or
  /// stored from an earlier one — or null.
  String? textOf(WeftMessage message);

  /// Transcribes the newest voice messages of [messages] that have no
  /// transcript yet, waiting at most [wait] — or joins a transcription
  /// already running for one. Does nothing when transcription is off, not
  /// set up, or not allowed for the message's network.
  Future<void> transcribeRecent(
    Iterable<WeftMessage> messages, {
    int max = kAiVoicesPerPrompt,
    Duration? wait,
  });
}

/// [messages] with every voice message's known transcript attached, so the
/// transcript lines read its words rather than `[voice message]`.
List<WeftMessage> withTranscripts(
  Iterable<WeftMessage> messages,
  String? Function(WeftMessage message)? textOf,
) => [
  for (final m in messages)
    if (textOf != null && m.canTranscribe && (m.transcript ?? '').isEmpty)
      switch (textOf(m)) {
        final text? when text.trim().isNotEmpty => m.copyWith(transcript: text),
        _ => m,
      }
    else
      m,
];

/// Transcribes what is needed of [messages] for a prompt and returns them
/// with their transcripts attached. [voices] null leaves them as they are.
Future<List<WeftMessage>> heardMessages(
  VoiceTranscripts? voices,
  Iterable<WeftMessage> messages, {
  Duration? wait = kVoiceTranscribeWait,
}) async {
  if (voices == null) return messages.toList(growable: false);
  try {
    await voices.transcribeRecent(messages, wait: wait);
  } on Object {
    // A transcription that failed leaves the placeholder; the prompt goes on.
  }
  return withTranscripts(messages, voices.textOf);
}

/// Transcripts already stored, and nothing more: for an engine that has no
/// transcription of its own — the headless one a push boots — so a voice
/// note transcribed earlier still reads as its words there.
class StoredVoiceTranscripts implements VoiceTranscripts {
  const StoredVoiceTranscripts(this._lookup);

  final String? Function(String eventId, String roomId) _lookup;

  @override
  String? textOf(WeftMessage message) {
    final own = message.transcript;
    if (own != null && own.trim().isNotEmpty) return own;
    if (!message.canTranscribe) return null;
    final text = _lookup(message.eventId, message.roomId);
    return text == null || text.trim().isEmpty ? null : text;
  }

  @override
  Future<void> transcribeRecent(
    Iterable<WeftMessage> messages, {
    int max = kAiVoicesPerPrompt,
    Duration? wait,
  }) async {}
}
