import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import 'sticker_providers.dart';

/// A sticker or a pack cover, drawn from [stickerImageProvider].
///
/// Until the picture is there — not cached and not to be downloaded, still on
/// its way, or broken — a quiet placeholder of the same size stands in, so a
/// grid does not jump as the pictures arrive.
class StickerImage extends ConsumerWidget {
  const StickerImage(this.mxc, {super.key, this.size = 64});

  final String? mxc;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final url = mxc;
    final bytes = url == null ? null : ref.watch(stickerImageProvider(url));
    final data = bytes?.value;
    return SizedBox.square(
      dimension: size,
      child: data == null
          ? Icon(
              Icons.sticky_note_2_outlined,
              size: size * 0.5,
              color: context.colors.outline,
            )
          : Image.memory(
              data,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (context, _, _) => Icon(
                Icons.broken_image_outlined,
                size: size * 0.5,
                color: context.colors.outline,
              ),
            ),
    );
  }
}
