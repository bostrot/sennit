import 'package:background_downloader/background_downloader.dart' as bd;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/attachments/background_upload.dart';

void main() {
  final task = bd.UploadTask(url: 'https://hs/upload', filename: 'x.bin');

  test('only large uploads go to the transfer service', () {
    final uploader = NativeBackgroundUploader(minBytes: 100);
    expect(uploader.handles(99), isFalse);
    expect(uploader.handles(100), isTrue);
    expect(
      NativeBackgroundUploader().handles(2 * 1024 * 1024),
      isFalse,
      reason: 'a photo is done long before suspension matters',
    );
  });

  test('a finished upload hands back the server answer', () {
    final answer = NativeBackgroundUploader.answerFor(
      bd.TaskStatusUpdate(
        task,
        bd.TaskStatus.complete,
        null,
        '{"content_uri":"mxc://hs/a"}',
        null,
        200,
      ),
    );
    expect(answer.statusCode, 200);
    expect(answer.body, contains('mxc://hs/a'));
  });

  test('a refusal is an answer, so the transport can say why', () {
    final answer = NativeBackgroundUploader.answerFor(
      bd.TaskStatusUpdate(
        task,
        bd.TaskStatus.failed,
        bd.TaskHttpException('too large', 413),
        '{"errcode":"M_TOO_LARGE"}',
      ),
    );
    expect(answer.statusCode, 413);
    expect(answer.body, contains('M_TOO_LARGE'));
  });

  test('no answer at all is thrown', () {
    expect(
      () => NativeBackgroundUploader.answerFor(
        bd.TaskStatusUpdate(
          task,
          bd.TaskStatus.failed,
          bd.TaskConnectionException('offline'),
        ),
      ),
      throwsA(anything),
    );
    expect(
      () => NativeBackgroundUploader.answerFor(
        bd.TaskStatusUpdate(task, bd.TaskStatus.canceled),
      ),
      throwsA(anything),
    );
  });
}
