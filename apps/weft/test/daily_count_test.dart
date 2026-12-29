import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/providers.dart' show clockProvider;
import 'package:weft/app/stores.dart';
import 'package:weft/app/usage_stats_providers.dart';
import 'package:weft/services/analytics/daily_count.dart';
import 'package:weft/services/analytics/usage_consent.dart';
import 'package:weft/services/analytics/usage_stats.dart';
import 'package:weft/services/backup/backup_service.dart' show kSennitVersion;
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;
import 'package:weft_store/weft_store.dart';

typedef _Request = ({
  String method,
  String path,
  Map<String, String> headers,
  Map<String, Object?> body,
});

/// The daily "App opened", against a server on this machine: what arrives
/// there is what Plausible would get.
void main() {
  late HttpServer server;
  late List<_Request> got;
  late WeftStores stores;
  late DateTime now;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    got = [];
    server.listen((request) async {
      final headers = <String, String>{};
      request.headers.forEach((name, values) => headers[name] = '$values');
      got.add((
        method: request.method,
        path: request.uri.toString(),
        headers: headers,
        body:
            jsonDecode(await utf8.decodeStream(request))
                as Map<String, Object?>,
      ));
      request.response.statusCode = 202;
      await request.response.close();
    });
    stores = WeftStores.inMemory();
    now = DateTime.utc(2027, 1, 5, 12);
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    stores.dispose();
    await server.close(force: true);
  });

  /// As the app has it, but to this machine.
  UsageSender local(int port) => plausibleSender(
    'http://127.0.0.1:$port',
    tellsScreenWidth: () =>
        UsageConsent.of(stores.settings) == UsageConsent.earlier,
  );

  /// One run of the app: its providers are new, its settings are not.
  ProviderContainer start({UsageSender? sender}) {
    final c = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        clockProvider.overrideWithValue(() => now),
        usageSenderProvider.overrideWithValue(sender ?? local(server.port)),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  void answer(ProviderContainer c, {required bool yes}) {
    answerUsageStats(stores.settings, allowed: yes);
    c.read(settingsRevisionProvider.notifier).bump();
  }

  /// A yes as every version up to 1.0.53 wrote it.
  void answeredEarlier() => stores.settings
    ..setBool(WeftSettings.usageStatsAsked, value: true)
    ..setBool(WeftSettings.usageStats, value: true);

  /// Everything Sennit can report besides the daily count.
  void everything(ProviderContainer c) {
    c.read(usageStatsProvider)
      ..screen('/settings')
      ..bridgeConnected(ChatNetwork.signal)
      ..aiUsed(AiUsage.translate)
      ..deviceSyncOn()
      ..proPurchased(ProPurchaseSource.store)
      ..connectStopped(ChatNetwork.signal, ConnectObstacle.code);
  }

  /// The app comes to the front, and whatever it sends has arrived.
  Future<void> open(ProviderContainer c) async {
    await c.read(dailyCountProvider)!.opened();
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }

  test('no request before a yes, after a no or once switched off', () async {
    final c = start();
    await open(c);
    everything(c);
    answer(c, yes: false);
    now = now.add(const Duration(days: 1));
    await open(c);
    expect(got, isEmpty);
    // Nor does it note a day for somebody who is not counted.
    expect(stores.settings.getString(WeftSettings.usageCountedDay), isNull);

    answer(c, yes: true);
    await open(c);
    expect(got, hasLength(1));

    answer(c, yes: false);
    now = now.add(const Duration(days: 1));
    await open(c);
    everything(c);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(got, hasLength(1));
  });

  test('exactly this is sent, and nothing else', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final daily = DailyCount(
      stats: start().read(usageStatsProvider),
      day: (read: () => null, write: (_) => true),
      now: () => now,
      systemVersion: () async => 16,
    );
    answerUsageStats(stores.settings, allowed: true);
    await daily.opened();
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final request = got.single;
    expect(request.method, 'POST');
    expect(request.path, '/api/event');
    expect(request.body, {
      'domain': 'sennit.app',
      'name': 'App opened',
      'url': 'app://localhost/',
      'interactive': true,
      'props': {
        'app_version': kSennitVersion,
        'platform': 'android',
        'system_version': '16',
      },
    });
    expect(request.headers.keys.toSet(), {
      'user-agent',
      'content-type',
      'accept-encoding',
      'transfer-encoding',
      'host',
    });
    expect(
      request.headers['user-agent'],
      '[Mozilla/5.0 (android; rv:53.0) Gecko/20100101 Chrome/53.0]',
    );
  });

  test('a yes sends what the question names, and nothing else', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final c = start();
    answer(c, yes: true);
    everything(c);
    c.read(usageStatsProvider).started();
    await Future<void>.delayed(const Duration(milliseconds: 150));

    const always = {'app_version': kSennitVersion, 'platform': 'android'};
    Map<String, Object?> body(
      String name, {
      String page = '/',
      Map<String, String> detail = const {},
    }) => {
      'domain': 'sennit.app',
      'name': name,
      'url': 'app://localhost$page',
      'interactive': true,
      'props': {...always, ...detail},
    };
    // Not in there: Pro bought, what stopped somebody, the screen's width.
    expect(
      [for (final request in got) request.body],
      unorderedEquals([
        body('pageview', page: '/settings'),
        body('pageview'),
        body('Bridge connected', detail: {'network': 'signal'}),
        body('AI used', detail: {'feature': 'translate'}),
        body('Device sync on'),
      ]),
    );
    expect(c.read(usageStatsProvider).asksWhatStopped, isFalse);
  });

  test('an earlier yes keeps all it covered, without system builds', () async {
    answeredEarlier();
    final c = start();
    everything(c);
    c.read(usageStatsProvider)
      ..screen('/some-new')
      ..started();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    // Its own names for screens, and no start of the app.
    expect(got, hasLength(7));
    expect(c.read(usageStatsProvider).asksWhatStopped, isTrue);
    for (final request in got) {
      expect(
        request.body.containsKey('screen_width'),
        request.body['name'] != 'Connect stopped',
      );
      expect(
        '${request.headers} ${request.body}',
        isNot(contains(Platform.operatingSystemVersion)),
      );
      expect(request.body['props'], isNot(contains('system_version')));
    }
  });

  test('an earlier yes is counted, without the system version', () async {
    answeredEarlier();
    final c = start();
    await open(c);
    expect((got.single.body['props']! as Map).keys, {
      'app_version',
      'platform',
    });

    // Off and on again, under the text of today.
    answer(c, yes: false);
    answer(c, yes: true);
    now = now.add(const Duration(days: 1));
    await open(c);
    expect(got.last.body['props'], contains('system_version'));
  });

  test('once a day, over resumes and restarts', () async {
    answeredEarlier();
    for (var run = 0; run < 3; run++) {
      final c = start();
      await Future.wait([open(c), open(c), open(c)]);
      now = now.add(const Duration(hours: 3));
    }
    expect(got, hasLength(1));
  });

  test('the day changes at midnight UTC, wherever the phone is', () async {
    answeredEarlier();
    final c = start();
    now = DateTime.utc(2027, 1, 5, 23, 59, 59);
    await open(c);
    await open(c);
    expect(got, hasLength(1));
    // The same moment as the phone's own clock has it.
    now = DateTime.utc(2027, 1, 6).toLocal();
    await open(c);
    await open(c);
    expect(got, hasLength(2));
    now = DateTime.utc(2027, 1, 6, 23, 59, 59).toLocal();
    await open(c);
    expect(got, hasLength(2));
    expect(
      stores.settings.getString(WeftSettings.usageCountedDay),
      '2027-01-06',
    );
  });

  test('a clock set back counts no day twice, and not for ever', () async {
    answeredEarlier();
    final c = start();
    await open(c);
    now = now.add(const Duration(days: 400));
    await open(c);
    expect(got, hasLength(2));
    now = DateTime.utc(2027, 1, 5, 15);
    await open(c);
    expect(got, hasLength(2));
    now = DateTime.utc(2027, 1, 6);
    await open(c);
    expect(got, hasLength(3));
  });

  test('a server that does not answer is not asked again that day', () async {
    answeredEarlier();
    final port = server.port;
    await server.close(force: true);
    var tries = 0;
    final real = local(port);
    final c = start(
      sender: ({required name, required page, required props}) {
        tries++;
        return real(name: name, page: page, props: props);
      },
    );
    await open(c);
    await open(c);
    expect(tries, 1);
  });

  test('a build that is not a release sends nothing at all', () async {
    answeredEarlier();
    final c = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(c.dispose);
    var clients = 0;
    await HttpOverrides.runZoned(
      () async {
        await open(c);
        c.read(usageStatsProvider).screen('/settings');
        await Future<void>.delayed(const Duration(milliseconds: 80));
      },
      createHttpClient: (_) {
        clients++;
        throw StateError('a client was made');
      },
    );
    expect(clients, 0);
    expect(stores.settings.getString(WeftSettings.usageCountedDay), isNotNull);
  });

  test('two starts in the same moment count one device', () async {
    final folder = Directory.systemTemp.createTempSync('sennit_count');
    addTearDown(() => folder.deleteSync(recursive: true));
    final path = '${folder.path}/weft.sqlite';
    await WeftDatabase.loadEngine();
    WeftDatabase.openAt(path)
      ..raw.execute('CREATE TABLE test_ready (day INTEGER)')
      ..dispose();
    final sent = await Future.wait([
      _inAnotherCopy(path),
      _inAnotherCopy(path),
    ]);
    expect(sent[0] + sent[1], _days);
  });

  test(
    'a browser sends what the app does, and no address of its own',
    () async {
      answeredEarlier();
      final c = start(
        sender: ({required name, required page, required props}) async =>
            got.add((
              method: '',
              path: '',
              headers: const {},
              body: browserEvent(
                name: name,
                page: page,
                props: props,
                screenWidth: '800',
              ),
            )),
      );
      c.read(usageStatsProvider).screen('/settings');
      expect(got.single.body, {
        'domain': 'sennit.app',
        'name': 'pageview',
        'url': 'app://localhost/settings',
        'interactive': true,
        'screen_width': '800',
        'props': {'app_version': kSennitVersion, 'platform': anything},
      });
    },
  );

  test('the main version out of what each system calls itself', () {
    for (final (platform, os, version) in [
      (TargetPlatform.android, 'Android 16 (API 36)', 16),
      (TargetPlatform.android, 'Android 8.1.0 (API 27)', 8),
      (TargetPlatform.iOS, 'iOS 26.2', 26),
      (TargetPlatform.iOS, 'iPadOS 18.7.1', 18),
      (TargetPlatform.macOS, 'macos Version 15.6 (Build 24G84)', 15),
      (
        TargetPlatform.windows,
        'windows "Windows 10 Pro" 10.0 (Build 26100)',
        11,
      ),
      (
        TargetPlatform.windows,
        'windows "Windows 10 Pro" 10.0 (Build 19045)',
        10,
      ),
      (TargetPlatform.linux, 'linux Linux 6.8.0-49-generic #49', 6),
      (TargetPlatform.android, '', null),
    ]) {
      expect(systemMainVersion(platform, os), version, reason: os);
    }
  });
}

const int _days = 60;

Future<int> _inAnotherCopy(String path) =>
    Isolate.run(() => _countedDays(path));

/// One of two copies of the app on the same database, opened at the same
/// moment of [_days] days. Returns how often it counted.
Future<int> _countedDays(String path) async {
  await WeftDatabase.loadEngine();
  final database = WeftDatabase.openAt(path);
  final settings = SettingsStore(database);
  final waiting = Stopwatch()..start();
  var sent = 0;
  for (var day = 0; day < _days; day++) {
    final daily = DailyCount(
      stats: UsageStats(
        consent: () => UsageConsent.current,
        send: ({required name, required page, required props}) async => sent++,
      ),
      day: countedDayIn(settings),
      now: () => DateTime.utc(2027).add(Duration(days: day)),
      systemVersion: () async => null,
    );
    // Not by the clock: a copy that falls behind would be on an older day.
    database.raw.execute('INSERT INTO test_ready VALUES (?)', [day]);
    while (database.raw.select('SELECT 1 FROM test_ready WHERE day = ?', [
          day,
        ]).length <
        2) {
      if (waiting.elapsed > const Duration(seconds: 25)) {
        throw StateError('the other copy did not come');
      }
    }
    await daily.opened();
  }
  database.dispose();
  return sent;
}
