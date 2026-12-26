/// A photo into the phone's real photo library, through the real channel.
///
/// Run on a device or simulator that may add photos:
///
/// ```sh
/// xcrun simctl privacy <udid> grant photos-add com.bostrot.weft   # iPhone
/// flutter test integration_test/photo_library_test.dart -d <device>
/// ```
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:weft/services/attachments/photo_library.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const library = PlatformPhotoLibrary();
  // CI runs this folder on a Linux desktop, which has no photo library.
  final onPhone =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  testWidgets('adds a photo, and leaves the original in place', (tester) async {
    expect(await library.isSupported(), isTrue);
    expect(await library.requestAccess(), isTrue);

    final bytes = await tester.runAsync(_picture);
    final folder = Directory.systemTemp.createTempSync('photo');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/4f1c.png')..writeAsBytesSync(bytes!);

    await library.addPhoto(file, name: 'IMG_20260304_093000.png');
    expect(file.readAsBytesSync(), bytes);
  }, skip: !onPhone);

  testWidgets('a file that is gone fails quietly', (tester) async {
    await expectLater(
      library.addPhoto(File('/nowhere/a.jpg'), name: 'a.jpg'),
      throwsA(isA<PhotoSaveException>()),
    );
  }, skip: !onPhone);
}

Future<List<int>> _picture() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 64, 48),
    ui.Paint()..color = const ui.Color(0xFF3366CC),
  );
  final image = await recorder.endRecording().toImage(64, 48);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}
