/// On-device transcription with Cohere Transcribe 2 through CrispASR, and an
/// honest refusal in the browser build, which cannot load a native library.
/// See `local_whisper.dart`, which this mirrors.
library;

export 'local_cohere_provider.dart'
    if (dart.library.js_interop) 'local_cohere_web.dart';
