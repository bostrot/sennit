import 'package:flutter_test/flutter_test.dart';

/// The same layout drawn at a phone's 3× density, for the contrast sweep.
///
/// `textContrastGuideline` takes a label's ink to be the commonest dark
/// colour inside its box. At 1× a 12px glyph's stems are a pixel wide, so on
/// a rasterizer with lighter anti-aliasing (FreeType, where the goldens are
/// drawn) the commonest dark colour is an edge shade, not the ink, and a
/// long helper line measured 1.86:1 in ink that passes 4.5:1 at 3×. At 3×
/// the stems are wide enough that the ink is what gets counted, on any
/// platform. The logical size is unchanged, so the layout is the same one.
Future<void> atPhoneDensity(WidgetTester tester) async {
  final logical = tester.view.physicalSize / tester.view.devicePixelRatio;
  tester.view.devicePixelRatio = 3.0;
  tester.view.physicalSize = logical * 3.0;
  await tester.pumpAndSettle();
}
