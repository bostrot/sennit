import 'dart:typed_data';

import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/media_sender.dart';
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_domain/weft_domain.dart';

import 'attachment_fixtures.dart';

/// A repository that knows what each quality comes to, without encoding
/// anything.
class MediaRepository extends DemoChatRepository implements MediaSender {
  MediaRepository({this.limitBytes, this.limitNetwork})
    : super(uploadTick: Duration.zero);

  final int? limitBytes;
  final ChatNetwork? limitNetwork;

  final List<AttachmentSource> forecasts = [];
  final List<AttachmentSource> released = [];

  @override
  bool get shrinksVideos => true;

  @override
  Future<MediaForecast> forecastAttachment(
    String chatId,
    AttachmentSource source,
  ) async {
    forecasts.add(source);
    final kind = messageKindFor(sniffMimeType(source));
    final part =
        source.asFile || kind == MessageKind.file || kind == MessageKind.audio
        ? 1.0
        : switch (source.quality ?? MediaQuality.standard) {
            MediaQuality.standard => 0.25,
            MediaQuality.smaller => 0.05,
            MediaQuality.original => 1.0,
          };
    return MediaForecast(
      sizeBytes: (source.sizeBytes * part).round(),
      estimated: kind == MessageKind.video && part < 1,
      limitBytes: limitBytes,
      network: limitNetwork,
      canShrink: part == 1 && kind != MessageKind.file,
    );
  }

  @override
  Future<void> resendUpload(String taskId, {required bool smaller}) async {}

  @override
  void releaseAttachments(Iterable<AttachmentSource> sources) =>
      released.addAll(sources);
}

/// A photo, a video and a document, as a picker hands them over.
final List<AttachmentSource> pickedMedia = [
  AttachmentSource(
    filename: '/tmp/harbour.jpg',
    sizeBytes: 4200 * 1000,
    header: Uint8List.sublistView(kPhoto, 0, 64),
  ),
  AttachmentSource(
    filename: '/tmp/waves.mp4',
    sizeBytes: 126 * 1000 * 1000,
    header: Uint8List.fromList([
      0, 0, 0, 0x18, ...'ftypmp42'.codeUnits, 0, 0, 0, 0, //
    ]),
  ),
  AttachmentSource(
    filename: '/tmp/quarterly-report.pdf',
    sizeBytes: 2400 * 1000,
    header: Uint8List.fromList('%PDF-1.7\n'.codeUnits),
  ),
];
