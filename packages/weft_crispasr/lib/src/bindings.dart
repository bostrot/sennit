@DefaultAsset('package:weft_crispasr/weft_crispasr.dart')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// `weft_asr_model*`, opaque.
final class WeftAsrModel extends Opaque {}

@Native<Pointer<Utf8> Function()>(symbol: 'weft_asr_version')
external Pointer<Utf8> weftAsrVersion();

@Native<Pointer<WeftAsrModel> Function(Pointer<Utf8>, Int32, Int32)>(
  symbol: 'weft_asr_open',
)
external Pointer<WeftAsrModel> weftAsrOpen(
  Pointer<Utf8> modelPath,
  int threads,
  int useGpu,
);

@Native<Void Function(Pointer<WeftAsrModel>)>(symbol: 'weft_asr_close')
external void weftAsrClose(Pointer<WeftAsrModel> model);

@Native<
  Pointer<Utf8> Function(
    Pointer<WeftAsrModel>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Int32,
    Pointer<Char>,
    Int32,
  )
>(symbol: 'weft_asr_transcribe_file')
external Pointer<Utf8> weftAsrTranscribeFile(
  Pointer<WeftAsrModel> model,
  Pointer<Utf8> audioPath,
  Pointer<Utf8> language,
  int clean,
  Pointer<Char> error,
  int errorCapacity,
);

@Native<Void Function(Pointer<Utf8>)>(symbol: 'weft_asr_free_string')
external void weftAsrFreeString(Pointer<Utf8> text);
