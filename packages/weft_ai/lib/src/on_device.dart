/// What the package knows of the model on the phone: the address the AI
/// settings store for it, and what runs it.
///
/// The runtime itself (llama.cpp, the model files, the memory checks) stays
/// in the app, which implements [OnDeviceRuntime].
library;

/// The base URL the AI settings store for the "On this phone" provider.
///
/// Every AI feature reads one base URL and posts OpenAI-style chat
/// completions to it, so the on-device model is given one too: `.invalid` is
/// reserved and never resolves, and the app's AI client answers this host itself
/// from the model on the phone instead of sending anything anywhere.
const String kOnDeviceLlmBaseUrl = 'http://on-device.invalid/v1';

/// The host of [kOnDeviceLlmBaseUrl].
const String kOnDeviceLlmHost = 'on-device.invalid';

/// Whether [baseUrl] is the on-device provider's.
bool isOnDeviceLlm(String? baseUrl) =>
    Uri.tryParse((baseUrl ?? '').trim())?.host.toLowerCase() ==
    kOnDeviceLlmHost;

/// The context the on-device model runs with when the user has set none.
///
/// A phone's CPU reads a prompt at tens of tokens a second, not thousands, so
/// a big window is mostly a slow one; 4096 holds every feature's prompt with
/// room for its answer.
const int kOnDeviceDefaultContextTokens = 4096;

/// The longest answer an on-device feature asks for when the user has set
/// none: a quick message or a reply, not an essay.
const int kOnDeviceAnswerTokens = 1024;

/// What runs a model: llama.cpp in production, a fake in tests.
abstract class OnDeviceRuntime {
  Future<void> load(
    String path, {
    required int contextTokens,
    required int threads,
  });

  /// Streams the text [prompt] continues with. Ends early, normally, after
  /// [cancel].
  Stream<String> generate(
    String prompt, {
    required int maxTokens,
    required double temperature,
    required double topP,
    required int topK,
    required List<String> stop,
  });

  void cancel();

  Future<int> countTokens(String text);

  Future<void> unload();
}
