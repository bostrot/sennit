import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:weft_attachments/weft_attachments.dart';

/// A photo scaled and re-encoded for sending.
@immutable
class ShrunkImage {
  const ShrunkImage({required this.bytes, required this.mimeType});

  final Uint8List bytes;

  /// `image/jpeg`, or `image/png` for a picture with transparency, which a
  /// JPEG would fill in black.
  final String mimeType;
}

/// [bytes] scaled to [plan], on a background isolate; null when they will not
/// decode, cannot be brought under [ShrinkPlan.maxBytes], or show a screenshot
/// or drawing the plan wants left alone.
///
/// Re-encoding also drops the file's metadata, the location a camera wrote
/// into it included. The pixels are turned upright first, since the
/// orientation tag that said which way was up goes with the rest.
Future<ShrunkImage?> shrinkImage(Uint8List bytes, ShrinkPlan plan) =>
    compute(_shrink, (bytes: bytes, plan: plan));

/// The isolate body of [shrinkImage]. Top-level because `compute` cannot send
/// a closure.
ShrunkImage? _shrink(({Uint8List bytes, ShrinkPlan plan}) request) {
  final plan = request.plan;
  final decoded = img.decodeImage(request.bytes);
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) return null;
  final graphic = isGraphic(decoded);
  if (plan.keepGraphics && graphic) return null;
  var image = img.bakeOrientation(decoded);

  dropMetadata(image);

  // Text survives a mild JPEG at its own size better than being scaled down,
  // so a screenshot that has to lose weight tries that first.
  final edge = graphic ? null : plan.longestEdge;
  if (edge != null) image = _fit(image, edge);

  // Most PNGs carry an alpha channel and use none of it.
  final alpha = image.hasAlpha && image.any((p) => p.aNormalized < 1);
  var quality = graphic ? math.max(plan.jpegQuality, 92) : plan.jpegQuality;
  // Each round either lowers the JPEG quality a step or, once that has gone
  // as far as is still pleasant to look at, takes a quarter off the edges.
  // Eight rounds take a 48 MP photo below a megabyte; one that still does not
  // fit is not worth sending as a smudge.
  for (var round = 0; round < 8; round++) {
    final encoded = alpha
        ? img.encodePng(image)
        : img.encodeJpg(image, quality: quality);
    final max = plan.maxBytes;
    if (max == null || encoded.length <= max) {
      return ShrunkImage(
        bytes: encoded,
        mimeType: alpha ? 'image/png' : 'image/jpeg',
      );
    }
    if (!alpha && quality > 60) {
      quality = math.max(60, quality - 10);
    } else {
      image = _fit(image, (math.max(image.width, image.height) * 0.75).round());
    }
  }
  return null;
}

/// Forgets what the camera wrote into [image]: where it was, what it is, when.
///
/// `package:image` keeps all of it through a resize and writes it into
/// whatever it encodes next, a preview too. The colour profile stays, since
/// the pixels are still in its colours.
void dropMetadata(img.Image image) {
  image
    ..exif = img.ExifData()
    ..textData = null;
}

/// Whether [image] is drawn rather than photographed: a screenshot, a chart, a
/// logo. Those are made of flat areas, where a pixel equals its neighbour; a
/// camera's noise sees to it that a photo's pixels hardly ever do.
@visibleForTesting
bool isGraphic(img.Image image) {
  final stepX = math.max(1, image.width ~/ 200);
  final stepY = math.max(1, image.height ~/ 200);
  var pairs = 0;
  var equal = 0;
  for (var y = 0; y < image.height; y += stepY) {
    for (var x = 0; x + 1 < image.width; x += stepX) {
      final a = image.getPixel(x, y);
      final b = image.getPixel(x + 1, y);
      pairs++;
      if (a.r == b.r && a.g == b.g && a.b == b.b && a.a == b.a) equal++;
    }
  }
  return pairs > 0 && equal / pairs > 0.4;
}

img.Image _fit(img.Image image, int edge) {
  final longest = math.max(image.width, image.height);
  if (longest <= edge) return image;
  final scale = edge / longest;
  return img.copyResize(
    image,
    width: math.max(1, (image.width * scale).round()),
    height: math.max(1, (image.height * scale).round()),
    interpolation: img.Interpolation.average,
  );
}
