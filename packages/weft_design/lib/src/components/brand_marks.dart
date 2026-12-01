import 'package:flutter/widgets.dart';

/// Kleinanzeigen's mark, which Simple Icons has no glyph for.
///
/// Traced from the site's own favicon (kleinanzeigen.de/favicon.svg), drawn
/// in one colour at [size] like the Simple Icons glyphs beside it, so it sits
/// in the same chip and takes the same ink.
class KleinanzeigenMark extends StatelessWidget {
  const KleinanzeigenMark({super.key, required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _MarkPainter(color));
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter(this.color);

  final Color color;

  /// The favicon's 300-unit view box.
  static const double _box = 300;

  static final Path _path = Path()
    ..moveTo(210.481, 294)
    ..cubicTo(171.54, 294, 152.489, 266.962, 148.62, 261.375)
    ..cubicTo(137.126, 272.63, 119.774, 294, 88.519, 294)
    ..cubicTo(52.426, 294, 22, 266.862, 22, 222.862)
    ..lineTo(22, 76.138)
    ..cubicTo(22, 32.038, 52.476, 5, 88.519, 5)
    ..cubicTo(124.562, 5, 155.037, 33.717, 155.037, 75.468)
    ..cubicTo(162.074, 72.979, 169.541, 71.69, 177.217, 71.69)
    ..cubicTo(214.349, 71.69, 243.736, 101.976, 243.736, 138.38)
    ..cubicTo(243.736, 148.585, 241.797, 157.661, 237.559, 166.357)
    ..cubicTo(261.107, 176.853, 277, 200.472, 277, 227.31)
    ..cubicTo(277, 264.083, 247.154, 294, 210.481, 294)
    ..close()
    ..moveTo(164.703, 245.252)
    ..cubicTo(174.268, 261.914, 190.371, 271.77, 210.481, 271.77)
    ..cubicTo(234.93, 271.77, 254.83, 251.819, 254.83, 227.31)
    ..cubicTo(254.83, 207.919, 242.396, 191.046, 224.505, 185.109)
    ..lineTo(164.703, 245.262)
    ..lineTo(164.703, 245.252)
    ..close()
    ..moveTo(88.529, 27.23)
    ..cubicTo(66.459, 27.23, 44.18, 42.353, 44.18, 76.138)
    ..lineTo(44.18, 222.862)
    ..cubicTo(44.18, 256.647, 66.449, 271.77, 88.529, 271.77)
    ..cubicTo(106.05, 271.77, 115.736, 262.904, 131.359, 247.241)
    ..lineTo(138.275, 240.304)
    ..cubicTo(134.707, 229.639, 132.868, 217.804, 132.868, 205.07)
    ..lineTo(132.868, 76.138)
    ..cubicTo(132.868, 42.353, 110.598, 27.23, 88.519, 27.23)
    ..lineTo(88.529, 27.23)
    ..close()
    ..moveTo(155.047, 99.857)
    ..lineTo(155.047, 205.08)
    ..cubicTo(155.047, 211.037, 155.547, 216.705, 156.497, 222.042)
    ..lineTo(204.694, 173.724)
    ..cubicTo(218.697, 159.69, 221.566, 149.445, 221.566, 138.39)
    ..cubicTo(221.566, 114.771, 202.635, 93.93, 177.217, 93.93)
    ..cubicTo(169.311, 93.93, 161.744, 95.969, 155.047, 99.867)
    ..lineTo(155.047, 99.857)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / _box, size.height / _box);
    canvas.drawPath(_path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.color != color;
}

/// LinkedIn's "in" mark, which Simple Icons no longer carries.
///
/// The path is the one Simple Icons shipped before LinkedIn asked for its
/// removal: the rounded square with "in" cut out of it, so the chip's colour
/// shows through the letters as it does on LinkedIn's own logo.
class LinkedInMark extends StatelessWidget {
  const LinkedInMark({super.key, required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _LinkedInPainter(color));
}

class _LinkedInPainter extends CustomPainter {
  const _LinkedInPainter(this.color);

  final Color color;

  /// The glyph's 24-unit view box.
  static const double _box = 24;

  // Even-odd, so the letters and the dot are holes in the square.
  static final Path _path = Path()
    ..fillType = PathFillType.evenOdd
    ..moveTo(20.447, 20.452)
    ..lineTo(16.893, 20.452)
    ..lineTo(16.893, 14.883)
    ..cubicTo(16.893, 13.555, 16.866, 11.846, 15.041, 11.846)
    ..cubicTo(13.188, 11.846, 12.905, 13.291, 12.905, 14.785)
    ..lineTo(12.905, 20.452)
    ..lineTo(9.351, 20.452)
    ..lineTo(9.351, 9)
    ..lineTo(12.765, 9)
    ..lineTo(12.765, 10.561)
    ..lineTo(12.811, 10.561)
    ..cubicTo(13.288, 9.661, 14.448, 8.711, 16.181, 8.711)
    ..cubicTo(19.782, 8.711, 20.448, 11.081, 20.448, 14.166)
    ..lineTo(20.448, 20.452)
    ..close()
    ..moveTo(5.337, 7.433)
    ..cubicTo(4.193, 7.433, 3.274, 6.507, 3.274, 5.368)
    ..cubicTo(3.274, 4.23, 4.194, 3.305, 5.337, 3.305)
    ..cubicTo(6.477, 3.305, 7.401, 4.23, 7.401, 5.368)
    ..cubicTo(7.401, 6.507, 6.476, 7.433, 5.337, 7.433)
    ..close()
    ..moveTo(7.119, 20.452)
    ..lineTo(3.555, 20.452)
    ..lineTo(3.555, 9)
    ..lineTo(7.119, 9)
    ..lineTo(7.119, 20.452)
    ..close()
    ..moveTo(22.225, 0)
    ..lineTo(1.771, 0)
    ..cubicTo(0.792, 0, 0, 0.774, 0, 1.729)
    ..lineTo(0, 22.271)
    ..cubicTo(0, 23.227, 0.792, 24, 1.771, 24)
    ..lineTo(22.222, 24)
    ..cubicTo(23.2, 24, 24, 23.227, 24, 22.271)
    ..lineTo(24, 1.729)
    ..cubicTo(24, 0.774, 23.2, 0, 22.222, 0)
    ..lineTo(22.225, 0)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / _box, size.height / _box);
    canvas.drawPath(_path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_LinkedInPainter old) => old.color != color;
}

/// Slack's hash mark, which Simple Icons no longer carries.
///
/// The path is the one Simple Icons shipped before Slack asked for its
/// removal: four pairs of rounded bars around an open centre, in one colour
/// like the glyphs beside it.
class SlackMark extends StatelessWidget {
  const SlackMark({super.key, required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _SlackPainter(color));
}

class _SlackPainter extends CustomPainter {
  const _SlackPainter(this.color);

  final Color color;

  /// The glyph's 24-unit view box.
  static const double _box = 24;

  static final Path _path = Path()
    ..moveTo(5.042, 15.165)
    ..arcToPoint(
      const Offset(2.522, 17.688),
      radius: const Radius.circular(2.528),
    )
    ..arcToPoint(const Offset(0, 15.165), radius: const Radius.circular(2.528))
    ..arcToPoint(
      const Offset(2.522, 12.645),
      radius: const Radius.circular(2.527),
    )
    ..lineTo(5.042, 12.645)
    ..lineTo(5.042, 15.165)
    ..close()
    ..moveTo(6.313, 15.165)
    ..arcToPoint(
      const Offset(8.834, 12.645),
      radius: const Radius.circular(2.527),
    )
    ..arcToPoint(
      const Offset(11.355, 15.165),
      radius: const Radius.circular(2.527),
    )
    ..lineTo(11.355, 21.478)
    ..arcToPoint(const Offset(8.834, 24), radius: const Radius.circular(2.528))
    ..arcToPoint(
      const Offset(6.313, 21.478),
      radius: const Radius.circular(2.528),
    )
    ..lineTo(6.313, 15.165)
    ..close()
    ..moveTo(8.834, 5.042)
    ..arcToPoint(
      const Offset(6.313, 2.522),
      radius: const Radius.circular(2.528),
    )
    ..arcToPoint(const Offset(8.834, 0), radius: const Radius.circular(2.528))
    ..arcToPoint(
      const Offset(11.355, 2.522),
      radius: const Radius.circular(2.528),
    )
    ..lineTo(11.355, 5.042)
    ..lineTo(8.834, 5.042)
    ..close()
    ..moveTo(8.834, 6.313)
    ..arcToPoint(
      const Offset(11.355, 8.834),
      radius: const Radius.circular(2.528),
    )
    ..arcToPoint(
      const Offset(8.834, 11.355),
      radius: const Radius.circular(2.528),
    )
    ..lineTo(2.522, 11.355)
    ..arcToPoint(const Offset(0, 8.834), radius: const Radius.circular(2.528))
    ..arcToPoint(
      const Offset(2.522, 6.313),
      radius: const Radius.circular(2.528),
    )
    ..lineTo(8.834, 6.313)
    ..close()
    ..moveTo(18.956, 8.834)
    ..arcToPoint(
      const Offset(21.478, 6.313),
      radius: const Radius.circular(2.528),
    )
    ..arcToPoint(const Offset(24, 8.834), radius: const Radius.circular(2.528))
    ..arcToPoint(
      const Offset(21.478, 11.355),
      radius: const Radius.circular(2.528),
    )
    ..lineTo(18.956, 11.355)
    ..lineTo(18.956, 8.834)
    ..close()
    ..moveTo(17.688, 8.834)
    ..arcToPoint(
      const Offset(15.165, 11.355),
      radius: const Radius.circular(2.528),
    )
    ..arcToPoint(
      const Offset(12.645, 8.834),
      radius: const Radius.circular(2.527),
    )
    ..lineTo(12.645, 2.522)
    ..arcToPoint(const Offset(15.165, 0), radius: const Radius.circular(2.527))
    ..arcToPoint(
      const Offset(17.688, 2.522),
      radius: const Radius.circular(2.528),
    )
    ..lineTo(17.688, 8.834)
    ..close()
    ..moveTo(15.165, 18.956)
    ..arcToPoint(
      const Offset(17.688, 21.478),
      radius: const Radius.circular(2.528),
    )
    ..arcToPoint(const Offset(15.165, 24), radius: const Radius.circular(2.528))
    ..arcToPoint(
      const Offset(12.645, 21.478),
      radius: const Radius.circular(2.527),
    )
    ..lineTo(12.645, 18.956)
    ..lineTo(15.165, 18.956)
    ..close()
    ..moveTo(15.165, 17.688)
    ..arcToPoint(
      const Offset(12.645, 15.165),
      radius: const Radius.circular(2.527),
    )
    ..arcToPoint(
      const Offset(15.165, 12.645),
      radius: const Radius.circular(2.526),
    )
    ..lineTo(21.478, 12.645)
    ..arcToPoint(const Offset(24, 15.165), radius: const Radius.circular(2.527))
    ..arcToPoint(
      const Offset(21.478, 17.688),
      radius: const Radius.circular(2.528),
    )
    ..lineTo(15.165, 17.688)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / _box, size.height / _box);
    canvas.drawPath(_path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SlackPainter old) => old.color != color;
}
