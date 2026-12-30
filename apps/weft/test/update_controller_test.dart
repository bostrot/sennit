import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/update_providers.dart';
import 'package:weft/services/update/app_update.dart';
import 'package:weft/services/update/update_service.dart';
import 'package:weft_store/weft_store.dart';

void main() {
  late WeftStores stores;
  late List<String> posted;
  late int requests;

  ProviderContainer container({
    InstallSource source = InstallSource.windowsZip,
    List<Map<String, Object?>>? releases,
  }) {
    final c = ProviderContainer(
      overrides: [
        storesBootstrapProvider.overrideWith((ref) async => stores),
        storesProvider.overrideWithValue(stores),
        installSourceProvider.overrideWith((ref) async => source),
        updateCheckerProvider.overrideWithValue(
          UpdateChecker(
            client: MockClient((request) async {
              requests++;
              return http.Response(
                jsonEncode(
                  releases ??
                      [
                        {
                          'tag_name': 'v99.0.0',
                          'body': '- Polls\n- Stickers',
                          'assets': <Object>[],
                        },
                      ],
                ),
                200,
              );
            }),
          ),
        ),
        updateNotificationProvider.overrideWithValue(
          (title, body) async => posted.add('$title|$body'),
        ),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  setUp(() {
    stores = WeftStores.inMemory();
    posted = [];
    requests = 0;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('announces a new version once, with its topic lines', () async {
    final c = container();
    await c.read(updateControllerProvider.notifier).check();
    await c.read(updateControllerProvider.notifier).check(manual: true);

    expect(c.read(updateControllerProvider), isA<UpdateAvailable>());
    expect(posted, hasLength(1));
    expect(posted.single, endsWith('|Polls · Stickers'));
    expect(
      stores.settings.getString(WeftSettings.updateNotifiedVersion),
      '99.0.0',
    );
    expect(stores.settings.getInt(WeftSettings.updateLastCheckMs), isNotNull);
  });

  test('stays quiet when notifications are off, but still shows it', () async {
    stores.settings.setBool(WeftSettings.updateNotify, value: false);
    final c = container();
    await c.read(updateControllerProvider.notifier).check();

    expect(c.read(updateControllerProvider), isA<UpdateAvailable>());
    expect(posted, isEmpty);
  });

  test('up to date says so', () async {
    final c = container(
      releases: [
        {'tag_name': 'v0.0.1', 'assets': <Object>[]},
      ],
    );
    await c.read(updateControllerProvider.notifier).check(manual: true);

    expect(
      c.read(updateControllerProvider),
      isA<UpdateIdle>().having((s) => s.upToDate, 'upToDate', isTrue),
    );
  });

  test('a store build never reads the release page', () async {
    final c = container(source: InstallSource.playStore);
    await c.read(updateControllerProvider.notifier).start();

    expect(requests, 0);
    expect(c.read(updateControllerProvider), isA<UpdateIdle>());
  });

  test('a release without a file for this device fails readably', () async {
    final c = container();
    final controller = c.read(updateControllerProvider.notifier);
    await controller.start();
    await controller.download();

    expect(
      c.read(updateControllerProvider),
      isA<UpdateFailed>().having((s) => s.error, 'error', UpdateError.noAsset),
    );
  });

  test('the checks start once a slow index opens', () async {
    final attempts = <Completer<WeftStores>>[];
    final c = ProviderContainer(
      overrides: [
        storesBootstrapProvider.overrideWith((ref) {
          attempts.add(Completer<WeftStores>());
          return attempts.last.future;
        }),
        installSourceProvider.overrideWith(
          (ref) async => InstallSource.windowsZip,
        ),
        updateCheckerProvider.overrideWithValue(
          UpdateChecker(
            client: MockClient((request) async {
              requests++;
              return http.Response('[]', 200);
            }),
          ),
        ),
      ],
    );
    addTearDown(c.dispose);

    final started = c.read(updateControllerProvider.notifier).start();
    await pumpEventQueue();
    attempts.single.completeError(const IndexKeyUnavailableException());
    await pumpEventQueue();
    expect(requests, 0);

    c.invalidate(storesBootstrapProvider);
    c.read(storesBootstrapProvider);
    await pumpEventQueue();
    attempts.last.complete(stores);
    await started;
    expect(requests, 1);
  });
}
