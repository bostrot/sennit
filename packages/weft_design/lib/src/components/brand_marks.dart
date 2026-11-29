import 'package:flutter/widgets.dart';

/// Kleinanzeigen's mark, for the one network Simple Icons has no glyph for.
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
