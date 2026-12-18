/// Whether pictures that move — GIFs, animated stickers, animated avatars —
/// move by themselves.
///
/// Two answers decide it: the app's own "Autoplay GIFs" switch, handed down
/// by [WeftAutoplay], and the system's reduce-motion setting. Either one
/// saying no holds every animation on its first frame until the reader asks
/// for it, which is what [WeftMotionGate] does.
library;

import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/widgets.dart';

/// The app's "Autoplay GIFs" switch, set once near the root.
///
/// Absent, pictures autoplay — unless the system asks for reduced motion,
/// which is honoured whatever the switch says.
class WeftAutoplay extends InheritedWidget {
  const WeftAutoplay({super.key, required this.enabled, required super.child});

  final bool enabled;

  /// Whether moving pictures under [context] play without being asked.
  static bool of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<WeftAutoplay>();
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return (scope?.enabled ?? true) && !reduced;
  }

  @override
  bool updateShouldNotify(WeftAutoplay oldWidget) =>
      oldWidget.enabled != enabled;
}

/// Holds [child]'s animations on their first frame unless [WeftAutoplay.of]
/// says they may run, or [playing] says the reader asked. [paused] holds them
/// whatever autoplay says: the reader stopped this one picture.
///
/// An animated `Image` stops advancing under a disabled [TickerMode]; the
/// frame it already decoded stays on screen, which is exactly a still. When
/// [playing], reduce motion is lifted for this subtree only: the tap was the
/// reader's own choice to see it move.
///
/// [badge] is drawn over the still and nowhere else, so a picture that moves
/// is never mistaken for a photo.
class WeftMotionGate extends StatelessWidget {
  const WeftMotionGate({
    super.key,
    required this.child,
    this.playing = false,
    this.paused = false,
    this.badge,
    this.badgeAlignment = Alignment.center,
  });

  final Widget child;
  final bool playing;

  /// The reader paused this picture. Wins over [playing] and autoplay; the
  /// frame on screen when it was paused is the one that stays.
  final bool paused;
  final Widget? badge;
  final AlignmentGeometry badgeAlignment;

  /// Whether [WeftMotionGate] would hold a picture still here.
  static bool holdsStill(
    BuildContext context, {
    bool playing = false,
    bool paused = false,
  }) => paused || (!playing && !WeftAutoplay.of(context));

  @override
  Widget build(BuildContext context) {
    if (playing && !paused) {
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: false),
        child: child,
      );
    }
    if (!paused && WeftAutoplay.of(context)) return child;
    final still = TickerMode(enabled: false, child: child);
    final over = badge;
    if (over == null) return still;
    // Passthrough, so the picture is laid out exactly as it would be without
    // the gate; the badge only ever sits on top of it.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        still,
        Positioned.fill(
          child: Align(alignment: badgeAlignment, child: over),
        ),
      ],
    );
  }
}

/// Whether [bytes] hold an image with more than one frame.
///
/// Read from the header alone, without decoding: a GIF with two graphic
/// control blocks or a looping extension, a WebP whose `VP8X` header sets the
/// animation flag, or a PNG carrying an `acTL` chunk before its pixels.
/// Anything else, or anything too short to tell, is a still.
bool isAnimatedImageBytes(Uint8List bytes) {
  if (_startsWith(bytes, const [0x47, 0x49, 0x46, 0x38])) return _gif(bytes);
  if (bytes.length >= 21 &&
      _startsWith(bytes, const [0x52, 0x49, 0x46, 0x46]) &&
      _at(bytes, 8, const [0x57, 0x45, 0x42, 0x50]) &&
      _at(bytes, 12, const [0x56, 0x50, 0x38, 0x58])) {
    return bytes[20] & 0x02 != 0;
  }
  if (_startsWith(bytes, const [0x89, 0x50, 0x4E, 0x47])) return _apng(bytes);
  return false;
}

bool _gif(Uint8List bytes) {
  var controls = 0;
  for (var i = 0; i + 2 < bytes.length; i++) {
    if (bytes[i] != 0x21) continue;
    // Graphic control extension: one per frame.
    if (bytes[i + 1] == 0xF9 && bytes[i + 2] == 0x04 && ++controls > 1) {
      return true;
    }
    // Application extension naming the looping block.
    if (bytes[i + 1] == 0xFF &&
        bytes[i + 2] == 0x0B &&
        _at(bytes, i + 3, 'NETSCAPE2.0'.codeUnits)) {
      return true;
    }
  }
  return false;
}

bool _apng(Uint8List bytes) {
  // Chunks follow the 8-byte signature: length, type, data, CRC.
  var i = 8;
  while (i + 8 <= bytes.length) {
    final length =
        (bytes[i] << 24) |
        (bytes[i + 1] << 16) |
        (bytes[i + 2] << 8) |
        bytes[i + 3];
    if (_at(bytes, i + 4, 'acTL'.codeUnits)) return true;
    if (_at(bytes, i + 4, 'IDAT'.codeUnits)) return false;
    i += 12 + length;
  }
  return false;
}

bool _startsWith(Uint8List bytes, List<int> prefix) => _at(bytes, 0, prefix);

bool _at(Uint8List bytes, int offset, List<int> expected) {
  if (offset + expected.length > bytes.length) return false;
  for (var i = 0; i < expected.length; i++) {
    if (bytes[offset + i] != expected[i]) return false;
  }
  return true;
}
