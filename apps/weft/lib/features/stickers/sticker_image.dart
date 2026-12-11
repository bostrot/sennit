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
          // An animated sticker holds its first frame when autoplay is off,
          // with a small play mark in the corner so it reads as one that
          // moves. A tap here picks the sticker, so it plays once sent.
          : WeftMotionGate(
              badge:
                  WeftMotionGate.holdsStill(context) &&
                      isAnimatedImageBytes(data)
                  ? _MovingMark(size: (size * 0.34).clamp(12, 20))
                  : null,
              badgeAlignment: AlignmentDirectional.bottomEnd,
              child: Image.memory(
                data,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                errorBuilder: (context, _, _) => Icon(
                  Icons.broken_image_outlined,
                  size: size * 0.5,
                  color: context.colors.outline,
                ),
              ),
            ),
    );
  }
}

/// The small play mark on a held-still animated sticker.
class _MovingMark extends StatelessWidget {
  const _MovingMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: context.colors.scrim.withValues(alpha: 0.55),
          shape: BoxShape.circle,
        ),
        child: Icon(
          Icons.play_arrow_rounded,
          size: size * 0.75,
          color: Colors.white,
        ),
      ),
    );
  }
}
