import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:weft_matrix/weft_matrix.dart' show shrinkImage;
import 'package:weft_store/weft_store.dart';

import '../services/ai/image_reading.dart';
import 'auto_reply_providers.dart' show autoReplyEndpointProvider;
import 'billing_providers.dart' show sennitAiEnabledProvider;
import 'llm_settings.dart';
import 'providers.dart' show chatRepositoryProvider;
import 'stores.dart';

/// Reads the text on a picture with the system's own recognizer —
/// `VNRecognizeTextRequest` on iOS and macOS, through
/// `com.bostrot.weft/text_recognition`. Nothing leaves the device.
class PlatformImageTextRecognizer implements ImageTextRecognizer {
  const PlatformImageTextRecognizer();

  static const _channel = MethodChannel('com.bostrot.weft/text_recognition');

  /// Whether this platform has a recognizer to ask. Android has none
  /// without Google's services, which Sennit does not need.
  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  Future<String?> recognize(Uint8List bytes) async {
    try {
      final text = await _channel.invokeMethod<String>('recognize', {
        'bytes': bytes,
      });
      return text == null || text.trim().isEmpty ? null : text;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('weft: text recognition: ${error.code}');
      return null;
    }
  }
}

/// The on-device text recognizer, or null where there is none. A provider so
/// tests can hand one in.
final imageTextRecognizerProvider = Provider<ImageTextRecognizer?>(
  (ref) => PlatformImageTextRecognizer.supported
      ? const PlatformImageTextRecognizer()
      : null,
);

/// The HTTP client a picture is read through; null for a fresh one per
/// request. A seam for tests, which answer for the model.
final imageReaderClientProvider = Provider<http.Client?>((ref) => null);

/// The model pictures go to, with its key, while the AI features are on —
/// see [visionEndpointOf] — or null.
VisionEndpoint? _visionFor(Ref ref) {
  if (ref.read(autoReplyEndpointProvider) == null) return null;
  final stores = storesOrNull(ref);
  if (stores == null) return null;
  final enabled = ref.read(sennitAiEnabledProvider);
  final vision = visionEndpointOf(stores.settings, sennitAiEnabled: enabled);
  if (vision == null) return null;
  return (
    baseUrl: vision.baseUrl,
    model: vision.model,
    apiKey: llmApiKeyOf(stores, sennitAiEnabled: enabled),
  );
}

/// The one [ImageReader] of the session: every AI feature reads a picture
/// through it, so each picture is read once.
///
/// Everything is read per picture, never captured: a model switched or the
/// setting turned off applies to the next picture.
final imageReaderProvider = Provider<ImageReader>((ref) {
  final reader = ImageReader(
    vision: () => _visionFor(ref),
    bytesOf: (message) => ref
        .read(chatRepositoryProvider)
        .attachmentBytes(message.roomId, message.eventId, thumbnail: false),
    shrink: (bytes) async {
      final shrunk = await shrinkImage(bytes, kImageReadPlan);
      return shrunk == null
          ? null
          : (bytes: shrunk.bytes, mimeType: shrunk.mimeType);
    },
    recognizer: ref.watch(imageTextRecognizerProvider),
    // Only while some AI feature is on: without one, nothing would read
    // what was made of the picture.
    enabled: () =>
        ref.read(autoReplyEndpointProvider) != null &&
        (storesOrNull(
              ref,
            )?.settings.getBool(WeftSettings.aiReadImages, fallback: true) ??
            false),
    client: ref.watch(imageReaderClientProvider),
  );
  ref.onDispose(reader.clear);
  return reader;
});
