/// The on-device models Weft can install.
///
/// Every file is pinned to a commit and a digest rather than "latest", so an
/// install is reproducible and what arrives is what we tried. Everything here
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

/// The way a chat model expects a conversation to be written out.
enum PromptFormat { qwen }

/// Which of the app's own texts describes a model. The settings screens turn
/// it into the reader's language.
enum ModelText { cohereNano, whisperSmall, largeChat, smallChat }

/// One file belonging to a model.
class ModelFile {
  const ModelFile({
    required this.path,
    required this.sizeBytes,
    required this.sha256,
  });

  /// Where the file is in its model's repository.
  final String path;
  final int sizeBytes;

  /// Hex SHA-256 of the file, checked once it has downloaded. The revision is
  /// fixed, so the digest cannot legitimately change.
  final String sha256;

  /// The file's name on this device.
  String get name => path.split('/').last;
}

/// A model the user can install.
///
/// It describes itself in plain data: what the app does with a model follows
/// from these fields, never from which model it is.
class ModelSpec {
  const ModelSpec({
    required this.id,
    required this.displayName,
    required this.description,
    required this.maker,
    required this.repo,
    required this.revision,
    required this.capability,
    required this.files,
    required this.memoryBytes,
    this.text,
    this.testedByUs = true,
    this.licence,
    this.promptFormat,
    this.speechRuntime = SpeechRuntime.whisper,
    this.languages,
  });

  final String id;
  final String displayName;

  /// English, for a model that has no [text].
  final String description;

  /// The app's own words for this model, or null to show [description].
  final ModelText? text;

  /// Who trained the model.
  final String maker;

  /// The Hugging Face repository the files come from, as `owner/name`.
  final String repo;

  /// The commit of [repo] the files are taken from, all 40 characters of it.
  final String revision;

  /// Whether we tried this model in the app ourselves.
  final bool testedByUs;

  final ModelCapability capability;
  final List<ModelFile> files;
  final String? licence;

  /// About how much memory the model takes while it runs: the weights plus
  /// the runtime's working buffers, and for a chat model the cache of a
  /// default-sized context. Shown on its card, so a user can tell before a
  /// gigabyte download whether their device can hold it.
  final int memoryBytes;

  /// How a [ModelCapability.chat] model wants its prompt.
  final PromptFormat? promptFormat;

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

  /// Where [file] is downloaded from: always the same bytes, because
  /// [revision] is a commit and not a branch.
  Uri urlOf(ModelFile file) =>
      Uri.parse('https://huggingface.co/$repo/resolve/$revision/${file.path}');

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
    maker: 'sentence-transformers',
    repo: 'Xenova/all-MiniLM-L6-v2',
    revision: '751bff37182d3f1213fa05d7196b954e230abad9',
    capability: ModelCapability.embedding,
    memoryBytes: 100 * _mib,
    licence: 'Apache-2.0',
    files: [
      ModelFile(
        path: 'onnx/model_quantized.onnx',
        sizeBytes: 22972370,
        sha256:
            'afdb6f1a0e45b715d0bb9b11772f032c399babd23bfc31fed1c170afc848bdb1',
      ),
      ModelFile(
        path: 'vocab.txt',
        sizeBytes: 231508,
        sha256:
            '07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3',
      ),
    ],
  );

  /// Vector length [miniLm] emits, needed wherever its vectors are stored.
  static const int miniLmDimensions = 384;

  /// The smallest Whisper, quantised: no longer offered to anyone who does not
  /// have it (see `offeredSpeechModels`), and kept here so that it goes on
  /// working for those who do.
  static const ModelSpec whisperBase = ModelSpec(
    id: 'whisper-base-q5',
    displayName: 'Whisper Base (voice)',
    description:
        'Transcribes voice messages on this device. Good for clear speech; '
        'multilingual.',
    maker: 'OpenAI',
    repo: 'ggerganov/whisper.cpp',
    revision: '5359861c739e955e79d9a303bcbc70fb988958b1',
    capability: ModelCapability.speechToText,
    memoryBytes: 390 * _mib,
    licence: 'MIT',
    files: [
      ModelFile(
        path: 'ggml-base-q5_1.bin',
        sizeBytes: 59707625,
        sha256:
            '422f1ae452ade6f30a004d7e5c6a43195e4433bc370bf23fac9cc591f01a8898',
      ),
    ],
  );

  /// Whisper Small, quantised, for the languages [cohereNano] does not know.
  static const ModelSpec whisperSmall = ModelSpec(
    id: 'whisper-small-q5',
    displayName: 'Whisper Small (voice)',
    description:
        'Transcribes voice messages on this device in nearly every language, '
        'including those Cohere Nano does not know.',
    text: ModelText.whisperSmall,
    maker: 'OpenAI',
    repo: 'ggerganov/whisper.cpp',
    revision: '5359861c739e955e79d9a303bcbc70fb988958b1',
    capability: ModelCapability.speechToText,
    memoryBytes: 850 * _mib,
    licence: 'MIT',
    files: [
      ModelFile(
        path: 'ggml-small-q5_1.bin',
        sizeBytes: 190085487,
        sha256:
            'ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb',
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
  /// converter's parity set). Apache-2.0, ungated.
  static const ModelSpec cohereNano = ModelSpec(
    id: 'cohere-transcribe-2-nano-q5k',
    displayName: 'Cohere Nano (voice)',
    description:
        'Transcribes voice messages on this device. More accurate than '
        'Whisper in 14 languages.',
    text: ModelText.cohereNano,
    maker: 'Cohere',
    repo: 'cstr/cohere-transcribe-2.0-nano-GGUF',
    revision: 'e6ea048e799a67d0d41085ccb48d72f34a6aaecb',
    capability: ModelCapability.speechToText,
    speechRuntime: SpeechRuntime.cohere,
    languages: cohereNanoLanguages,
    memoryBytes: 520 * _mib,
    licence: 'Apache-2.0',
    files: [
      ModelFile(
        path: 'cohere-transcribe-2-nano-q5_k.gguf',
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
  /// best answers the phone can write, at 1.16 GB. Apache-2.0,
  /// ungated.
  static const ModelSpec bonsai8b = ModelSpec(
    id: 'bonsai-8b-q1',
    displayName: 'Bonsai 8B',
    description: 'Writes the AI features\' answers on this phone.',
    text: ModelText.largeChat,
    maker: 'PrismML',
    repo: 'prism-ml/Bonsai-8B-gguf',
    revision: '48516770dd04643643e9f9019a2a349cf26c5dbd',
    capability: ModelCapability.chat,
    promptFormat: PromptFormat.qwen,
    memoryBytes: 2080 * _mib,
    licence: 'Apache-2.0',
    files: [
      ModelFile(
        path: 'Bonsai-8B-Q1_0.gguf',
        sizeBytes: 1158654496,
        sha256:
            '284a335aa3fb2ced3b1b01fcb40b08aa783e3b70832767f0dd2e3fdfa134bd54',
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
    text: ModelText.smallChat,
    maker: 'PrismML',
    repo: 'prism-ml/Ternary-Bonsai-2-2B-gguf',
    revision: 'a6032a5089ac27e96be3a80c7b42d1ad0bd89887',
    capability: ModelCapability.chat,
    promptFormat: PromptFormat.qwen,
    memoryBytes: 970 * _mib,
    licence: 'Apache-2.0',
    files: [
      ModelFile(
        path: 'Ternary-Bonsai-2-2B-Q2_0.gguf',
        sizeBytes: 546689504,
        sha256:
            'c2893fa6f951daee8b7263d5f49b455e57989ef56417a22125b03566dc560650',
      ),
    ],
  );

  /// The models that ship with the app's list, best first in each group.
  static const List<ModelSpec> _builtIn = [
    miniLm,
    cohereNano,
    whisperSmall,
    whisperBase,
    bonsai8b,
    ternaryBonsai2b,
  ];

  /// Every model the app knows. This, [withCapability] and [byId] are the
  /// only ways to a model that is not named in code.
  static Iterable<ModelSpec> get all => _builtIn;

  /// The models that do [capability], best first.
  static Iterable<ModelSpec> withCapability(ModelCapability capability) =>
      all.where((spec) => spec.capability == capability);

  static ModelSpec? byId(String id) {
    for (final spec in all) {
      if (spec.id == id) return spec;
    }
    return null;
  }
}
