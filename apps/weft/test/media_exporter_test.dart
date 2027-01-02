import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/attachments/media_exporter.dart';
import 'package:weft/services/attachments/media_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('saveFailureOf', () {
    test('anything while staging is a download that did not work', () {
      expect(
        saveFailureOf(const SocketException('offline'), staging: true),
        SaveFailure.download,
      );
      expect(
        saveFailureOf(
          const MediaUnavailableException('could not be downloaded'),
          staging: true,
        ),
        SaveFailure.download,
      );
    });

    test('a full disk is said as one, staging or not', () {
      const full = FileSystemException(
        'write failed',
        '/data/x',
        OSError('No space left on device', 28),
      );
      expect(saveFailureOf(full, staging: true), SaveFailure.noSpace);
      expect(saveFailureOf(full, staging: false), SaveFailure.noSpace);
    });

    test('a write refused is storage, anything else unknown', () {
      expect(
        saveFailureOf(
          const FileSystemException('denied', '/x', OSError('denied', 13)),
          staging: false,
        ),
        SaveFailure.storage,
      );
      expect(
        saveFailureOf(UnimplementedError(), staging: false),
        SaveFailure.unknown,
      );
      expect(
        saveFailureOf(
          const MediaSaveException(SaveFailure.noSpace),
          staging: false,
        ),
        SaveFailure.noSpace,
      );
    });

    test('the log line carries no path or file name', () {
      const error = FileSystemException(
        'Cannot copy file',
        '/storage/emulated/0/Download/Krankenkasse.pdf',
        OSError('No space left on device', 28),
      );
      final line = saveFailureLogLine(error, SaveFailure.noSpace);
      expect(line, contains('noSpace'));
      expect(line, isNot(contains('Krankenkasse')));
      expect(line, isNot(contains('/storage')));
    });
  });

  group('the save dialog', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('opens in Downloads on Windows', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(
        await saveDialogFolder(
          downloads: () async => Directory('/home/downloads'),
        ),
        '/home/downloads',
      );
    });

    test('is left to itself elsewhere', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(
        await saveDialogFolder(downloads: () async => Directory('/x')),
        isNull,
      );
    });
  });

  group('PlatformMediaExporter on Android', () {
    late Directory dir;
    late File staged;
    final calls = <MethodCall>[];
    Object? Function(MethodCall call)? answer;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      dir = Directory.systemTemp.createTempSync('exporter');
      staged = File('${dir.path}/staged')..writeAsStringSync('hello');
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(PlatformMediaExporter.channel, (
            call,
          ) async {
            calls.add(call);
            return answer!(call);
          });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(PlatformMediaExporter.channel, null);
      dir.deleteSync(recursive: true);
    });

    test('can save, into Downloads, under the suggested name', () async {
      answer = (_) => 'Download/notes.txt';
      const exporter = PlatformMediaExporter();
      expect(exporter.canSave, isTrue);

      final where = await exporter.save(
        staged,
        suggestedName: 'notes.txt',
        mimeType: 'text/plain',
      );

      expect(where, 'Download/notes.txt');
      expect(calls.single.method, 'saveToDownloads');
      expect(calls.single.arguments, {
        'path': staged.path,
        'name': 'notes.txt',
        'mimeType': 'text/plain',
      });
    });

    test('a full device comes back as noSpace', () async {
      answer = (_) => throw PlatformException(code: 'no_space');
      await expectLater(
        const PlatformMediaExporter().save(staged, suggestedName: 'a.txt'),
        throwsA(
          isA<MediaSaveException>().having(
            (e) => e.reason,
            'reason',
            SaveFailure.noSpace,
          ),
        ),
      );
    });
  });
}
