/// On-device Cohere Transcribe 2 through CrispASR.
///
/// The native library is built from pinned CrispASR source by this package's
/// build hook (see `hook/build.dart` and `native/`). Where it could not be
/// built, [CohereTranscriber.isAvailable] is false and nothing here loads.
library;

export 'src/cohere_transcriber.dart';
