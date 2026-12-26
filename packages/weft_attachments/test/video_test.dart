import 'package:test/test.dart';
import 'package:weft_attachments/weft_attachments.dart';

void main() {
  const minute = 60 * 1000;
  VideoInfo video(int width, int height, {int durationMs = minute}) =>
      VideoInfo(width: width, height: height, durationMs: durationMs);

  int mbit(double rate, {int durationMs = minute}) =>
      (rate * 1000 * 1000 / 8 * durationMs / 1000).round();

  test('4K comes down to 1080p, or 720p to save data', () {
    final standard = planVideoShrink(
      video(3840, 2160),
      sizeBytes: mbit(50),
      quality: MediaQuality.standard,
    )!;
    expect((standard.width, standard.height), (1920, 1080));
    expect(standard.estimatedBytes, lessThan(mbit(50) ~/ 8));

    final smaller = planVideoShrink(
      video(3840, 2160),
      sizeBytes: mbit(50),
      quality: MediaQuality.smaller,
    )!;
    expect((smaller.width, smaller.height), (1280, 720));
    expect(smaller.estimatedBytes, lessThan(standard.estimatedBytes));
  });

  test('a video filmed upright stays upright', () {
    final plan = planVideoShrink(
      video(2160, 3840),
      sizeBytes: mbit(50),
      quality: MediaQuality.standard,
    )!;
    expect((plan.width, plan.height), (1080, 1920));
  });

  test('sizes come out even, which the encoder needs', () {
    final plan = planVideoShrink(
      video(1921, 1081),
      sizeBytes: mbit(40),
      quality: MediaQuality.smaller,
    )!;
    expect(plan.width.isEven && plan.height.isEven, isTrue);
  });

  test('the original, and a video that is light already, go as they are', () {
    expect(
      planVideoShrink(
        video(3840, 2160),
        sizeBytes: mbit(50),
        quality: MediaQuality.original,
      ),
      isNull,
    );
    expect(
      planVideoShrink(
        video(1280, 720),
        sizeBytes: mbit(2),
        quality: MediaQuality.standard,
      ),
      isNull,
    );
  });

  test('a small video is never scaled up', () {
    final plan = planVideoShrink(
      video(640, 480),
      sizeBytes: mbit(20),
      quality: MediaQuality.standard,
    )!;
    expect((plan.width, plan.height), (640, 480));
  });

  test('a limit lowers the bitrate, then the size', () {
    const limit = 10 * 1024 * 1024;
    final plan = planVideoShrink(
      video(1920, 1080),
      sizeBytes: mbit(17),
      quality: MediaQuality.standard,
      maxBytes: limit,
    )!;
    expect(plan.estimatedBytes, lessThan(limit));
    expect(plan.width, lessThan(1920));
  });

  test('a light video over the limit is planned all the same', () {
    final plan = planVideoShrink(
      video(1280, 720),
      sizeBytes: mbit(2),
      quality: MediaQuality.standard,
      maxBytes: mbit(1),
    );
    expect(plan!.estimatedBytes, lessThan(mbit(1)));
  });

  test('an hour does not fit into ten megabytes', () {
    const hour = 60 * minute;
    final plan = planVideoShrink(
      video(1920, 1080, durationMs: hour),
      sizeBytes: mbit(17, durationMs: hour),
      quality: MediaQuality.standard,
      maxBytes: 10 * 1024 * 1024,
    )!;
    expect(plan.estimatedBytes, greaterThan(10 * 1024 * 1024));
  });

  test('a file nobody could measure is not planned', () {
    expect(
      planVideoShrink(
        video(0, 0, durationMs: 0),
        sizeBytes: 100,
        quality: MediaQuality.standard,
      ),
      isNull,
    );
  });
}
