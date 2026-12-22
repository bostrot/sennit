import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:weft_ai/weft_ai.dart';

import 'ai_binding.dart';

/// What a picture is asked for.
enum ImageTask {
  /// A short description, for someone who cannot see the picture.
  describe,

  /// The text in it, as written: a screenshot, a receipt, a sign.
  readText,
}

/// The chat completion messages that ask a vision model about one picture.
///
/// The picture goes inline as a data URI — the form every OpenAI-compatible
/// vision server reads — so nothing about it is stored anywhere to fetch it
/// from.
List<Map<String, Object?>> imageRequest({
  required Uint8List bytes,
  required String mimeType,
  required ImageTask task,
  required String language,
}) {
  final instruction = switch (task) {
    ImageTask.describe =>
      'Describe this picture in two or three short sentences for someone '
          'who cannot see it. Answer in the language with the code '
          '$language. Output only the description.',
    ImageTask.readText =>
      'Write out all the text in this picture exactly as it appears, '
          'keeping its line breaks. Do not translate or explain it. If there '
          'is no text, answer with nothing.',
  };
  return [
    {
      'role': 'user',
      'content': [
        {'type': 'text', 'text': instruction},
        {
          'type': 'image_url',
          'image_url': {'url': 'data:$mimeType;base64,${base64Encode(bytes)}'},
        },
      ],
    },
  ];
}

/// Asks the vision model at [baseUrl] about one picture, on the user's tap.
///
/// Null when there is no answer — unreachable, timed out or empty. Like
/// every AI feature here, a picture leaves the device only because the user
/// asked about that one picture.
Future<String?> describeImage({
  required String baseUrl,
  required String model,
  String? apiKey,
  required Uint8List bytes,
  required String mimeType,
  required ImageTask task,
  required String language,
  LlmClient? client,
  Duration timeout = const Duration(seconds: 60),
  Future<void>? cancel,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  final url = Uri.parse('$base/chat/completions');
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
          'model': model,
          'temperature': 0.2,
          'messages': imageRequest(
            bytes: bytes,
            mimeType: mimeType,
            task: task,
            language: language,
          ),
        },
        maxTokens: task == ImageTask.readText ? 2048 : 256,
        timeout: timeout,
        cancel: cancel,
        what: 'image',
        optional: noThinkingOptions(base),
      ),
    );
    final text = answer.ok ? answer.content?.trim() : null;
    return text == null || text.isEmpty ? null : text;
  } on Object catch (error) {
    debugPrint('weft: image description against $url failed: $error');
    return null;
  } finally {
    if (owned) llm.close();
  }
}
