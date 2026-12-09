/// The on-device models Weft can install.
///
/// URLs and sizes are pinned to specific files rather than "latest", so an
/// install is reproducible and a size check means something. Everything here
/// must be downloadable without authentication — a gated repository turns
/// into a 401 for every user and a feature that can never switch on.
library;

/// What a model is for.
enum ModelCapability { embedding, speechToText, chat }

/// The native runtime that runs a speech model.
enum SpeechRuntime {
  /// whisper.cpp, through `whisper_ggml`.
  whisper,

  /// CrispASR's Cohere Transcribe 2 backend, through `weft_crispasr`.
  cohere,
}

/// One file belonging to a model.
class ModelFile {
  const ModelFile({
    required this.name,
    required this.url,
    required this.sizeBytes,
    this.sha256,
  });

  final String name;
  final String url;
  final int sizeBytes;

  /// Hex SHA-256 of the file, checked once it has downloaded. Set where the
  /// URL is pinned to a revision, so the digest cannot legitimately change.
  final String? sha256;
}

/// A model the user can install.
class ModelSpec {
  const ModelSpec({
    required this.id,
    required this.displayName,
    required this.description,
    required this.capability,
    required this.files,
    required this.memoryBytes,
    this.licence,
    this.speechRuntime = SpeechRuntime.whisper,
    this.languages,
  });

  final String id;
  final String displayName;
  final String description;
  final ModelCapability capability;
  final List<ModelFile> files;
  final String? licence;

  /// About how much memory the model takes while it runs: the weights plus
  /// the runtime's working buffers, and for a chat model the cache of a
  /// default-sized context. Shown on its card, so a user can tell before a
  /// gigabyte download whether their device can hold it.
  final int memoryBytes;

  /// What runs a [ModelCapability.speechToText] model.
  final SpeechRuntime speechRuntime;

  /// The ISO-639-1 languages a speech model transcribes, or null for all
  /// the languages the app offers.
  final Set<String>? languages;

  /// Whether this model transcribes [language]; a null language (detect it)
  /// is always supported.
  bool supportsLanguage(String? language) =>
      language == null ||
      language.isEmpty ||
      languages == null ||
      languages!.contains(language);

  int get totalBytes => files.fold(0, (sum, f) => sum + f.sizeBytes);
}

const int _mib = 1024 * 1024;

abstract final class ModelCatalog {
  /// Embedding model for on-device semantic search.
  ///
  /// MiniLM as quantised ONNX rather than the earlier Gecko `.tflite`: Weft's
  /// embedding runtime is ONNX Runtime, which every platform Sennit builds on
  /// can load — the Gecko file needed a LiteRT runtime and a SentencePiece
  /// tokeniser this app never had, so it downloaded and then did nothing.
  /// Apache-2.0, ungated, 384 dimensions, WordPiece vocabulary. English-first —
  /// a real trade, and far better than a model that cannot run.
  static const ModelSpec miniLm = ModelSpec(
    id: 'minilm-l6-v2',
    displayName: 'MiniLM L6 (search)',
    description:
        'Semantic search fully on this device — message text never leaves it. '
        'Tuned for English; other languages work, less precisely.',
    capability: ModelCapability.embedding,
    memoryBytes: 100 * _mib,
    licence: 'Apache-2.0',
    files: [
      ModelFile(
        name: 'model_quantized.onnx',
        url:
            'https://huggingface.co/Xenova/all-MiniLM-L6-v2/resolve/'
            'main/onnx/model_quantized.onnx',
        sizeBytes: 22972370,
      ),
      ModelFile(
        name: 'vocab.txt',
        url:
            'https://huggingface.co/Xenova/all-MiniLM-L6-v2/resolve/'
            'main/vocab.txt',
        sizeBytes: 231508,
      ),
    ],
  );

  /// Vector length [miniLm] emits, needed wherever its vectors are stored.
  static const int miniLmDimensions = 384;

  /// Whisper for on-device voice transcription, quantised.
  ///
  /// `base` covers most voice notes at a 60 MB download; `small` is markedly
  /// better on accents and noise at three times the size.
  static const ModelSpec whisperBase = ModelSpec(
    id: 'whisper-base-q5',
    displayName: 'Whisper Base (voice)',
    description:
        'Transcribes voice messages on this device. Good for clear speech; '
        'multilingual.',
    capability: ModelCapability.speechToText,
    memoryBytes: 390 * _mib,
    licence: 'MIT',
    files: [
      ModelFile(
        name: 'ggml-base-q5_1.bin',
        url:
            'https://huggingface.co/ggerganov/whisper.cpp/resolve/'
            'main/ggml-base-q5_1.bin',
        sizeBytes: 59707625,
      ),
    ],
  );

  static const ModelSpec whisperSmall = ModelSpec(
    id: 'whisper-small-q5',
    displayName: 'Whisper Small (voice)',
    description:
        'Noticeably better on accents, background noise and mixed languages. '
        'Three times the download of Base.',
    capability: ModelCapability.speechToText,
    memoryBytes: 850 * _mib,
    licence: 'MIT',
    files: [
      ModelFile(
        name: 'ggml-small-q5_1.bin',
        url:
            'https://huggingface.co/ggerganov/whisper.cpp/resolve/'
            'main/ggml-small-q5_1.bin',
        sizeBytes: 190085487,
      ),
    ],
  );

  /// Cohere Transcribe 2 Nano, on CrispASR, for voice messages.
  ///
  /// A 450M FastConformer encoder with a small decoder, trained on 14
  /// languages: more accurate than [whisperSmall] in those, and fast on a
  /// phone's CPU. It knows nothing else — no Hindi, Russian or Turkish — so
  /// a clip in another language goes to an installed Whisper model instead
  /// (see `onDeviceSpeechPlan`). Q5_K: about the accuracy of the 8-bit file
  /// at two thirds of its size (CER 0.22% against Cohere's reference on the
  /// converter's parity set). Apache-2.0, ungated; the URL is pinned to a
  /// revision and the digest is checked after the download.
  static const ModelSpec cohereNano = ModelSpec(
    id: 'cohere-transcribe-2-nano-q5k',
    displayName: 'Cohere Nano (voice)',
    description:
        'Transcribes voice messages on this device. More accurate than '
        'Whisper in 14 languages.',
    capability: ModelCapability.speechToText,
    speechRuntime: SpeechRuntime.cohere,
    languages: cohereNanoLanguages,
    memoryBytes: 520 * _mib,
    licence: 'Apache-2.0',
    files: [
      ModelFile(
        name: 'cohere-transcribe-2-nano-q5_k.gguf',
        url:
            'https://huggingface.co/cstr/cohere-transcribe-2.0-nano-GGUF/'
            'resolve/e6ea048e799a67d0d41085ccb48d72f34a6aaecb/'
            'cohere-transcribe-2-nano-q5_k.gguf',
        sizeBytes: 338856000,
        sha256:
            '3382370e11f8bc6bf69e98873af20fc8fdb04f30bdc57521640f740405f5acbe',
      ),
    ],
  );

  /// The languages Cohere Transcribe 2 was trained on.
  static const Set<String> cohereNanoLanguages = {
    'ar', 'de', 'el', 'en', 'es', 'fr', 'it', //
    'ja', 'ko', 'nl', 'pl', 'pt', 'vi', 'zh',
  };

  /// PrismML's 1-bit Bonsai 8B, for the AI features' "On this phone"
  /// provider.
  ///
  /// A Qwen3-8B whose every weight is one bit plus a scale per 128 — GGUF
  /// `Q1_0`, which stock llama.cpp runs on the CPU (NEON) and on Metal. The
  /// best answers the phone can write, at 1.16 GB. Apache-2.0, ungated; the
  /// URL is pinned to a revision, so the size below stays true.
  static const ModelSpec bonsai8b = ModelSpec(
    id: 'bonsai-8b-q1',
    displayName: 'Bonsai 8B',
    description: 'Writes the AI features\' answers on this phone.',
    capability: ModelCapability.chat,
    memoryBytes: 2080 * _mib,
    licence: 'Apache-2.0',
    files: [
      ModelFile(
        name: 'Bonsai-8B-Q1_0.gguf',
        url:
            'https://huggingface.co/prism-ml/Bonsai-8B-gguf/resolve/'
            '48516770dd04643643e9f9019a2a349cf26c5dbd/Bonsai-8B-Q1_0.gguf',
        sizeBytes: 1158654496,
      ),
    ],
  );

  /// Ternary Bonsai 2 2B, the smaller choice for phones with less memory.
  ///
  /// A Qwen3.5-2B with weights of -1, 0 or +1 — GGUF `Q2_0`, the ternary
  /// format stock llama.cpp runs (the smaller `PTQ1_0` file needs PrismML's
  /// fork). Half the download and a fraction of the memory of [bonsai8b],
  /// and three times as fast; plainer answers.
  static const ModelSpec ternaryBonsai2b = ModelSpec(
    id: 'ternary-bonsai-2-2b-q2',
    displayName: 'Ternary Bonsai 2 2B',
    description: 'A smaller, faster model for phones with less memory.',
    capability: ModelCapability.chat,
    memoryBytes: 970 * _mib,
    licence: 'Apache-2.0',
    files: [
      ModelFile(
        name: 'Ternary-Bonsai-2-2B-Q2_0.gguf',
        url:
            'https://huggingface.co/prism-ml/Ternary-Bonsai-2-2B-gguf/resolve/'
            'a6032a5089ac27e96be3a80c7b42d1ad0bd89887/'
            'Ternary-Bonsai-2-2B-Q2_0.gguf',
        sizeBytes: 546689504,
      ),
    ],
  );

  /// The search and voice models the local models screen offers.
  static const List<ModelSpec> all = [
    miniLm,
    whisperBase,
    whisperSmall,
    cohereNano,
  ];

  /// The chat models the local models screen offers for the AI features,
  /// best first.
  static const List<ModelSpec> chat = [bonsai8b, ternaryBonsai2b];

  static ModelSpec? byId(String id) {
    for (final spec in [...all, ...chat]) {
      if (spec.id == id) return spec;
    }
    return null;
  }
}
