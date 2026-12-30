import 'dart:math';

import 'package:test/test.dart';
import 'package:weft_sync/weft_sync.dart';

/// One device: its local values, its sync records and its clock.
class _Device {
  _Device(this.name, {required int Function() now})
    : clock = HlcClock(name, now: now);

  final String name;
  final HlcClock clock;
  final Map<String, String> local = {};
  Map<String, SyncRecord> state = {};
  Set<String> lost = {};

  /// A round against [snapshot]; returns the document to upload, if any.
  SyncDocument? round(SyncDocument? snapshot) {
    final r = reconcile(
      state: state,
      local: Map.of(local),
      remote: snapshot,
      clock: clock,
      lost: lost,
      mergeFor: (key) => key == links ? _union : null,
      expired: _expired,
    );
    for (final MapEntry(:key, :value) in r.apply.entries) {
      if (value == null) {
        local.remove(key);
      } else {
        local[key] = value;
      }
    }
    state = r.state;
    return r.upload ? r.document : null;
  }

  Map<String, String> synced({bool secrets = false}) => {
    for (final MapEntry(:key, :value) in local.entries)
      if (SyncPolicy.inScope(key, secrets: secrets)) key: value,
  };
}

const theme = 's:appearance.theme_mode';
const model = 's:ai.llm_model';
const pushKey = 's:notify.push_key';
const secretsGate = 's:sync.secrets';
const apiKey = 'x:llm_api_key';
const links = 'x:calendar_ics_url';
const mark = 's:now.mark.!anna:example.org';

/// The time every device's clock is read from.
var now = 1000;

/// A mark is the time it is over at, and its removal is kept for 500.
bool _expired(String key, String? value, Hlc? hlc) {
  if (key != mark) return false;
  if (value != null) return int.parse(value) <= now;
  return hlc != null && now - hlc.wall > 500;
}

/// A merge of comma-separated names.
String? _union({String? base, String? mine, String? theirs}) {
  Set<String> of(String? v) => {...?v?.split(',')};
  final (b, m, t) = (of(base), of(mine), of(theirs));
  final all = {
    for (final name in {...m, ...t})
      if ((m.contains(name) && t.contains(name)) || !b.contains(name)) name,
  };
  return all.isEmpty ? null : (all.toList()..sort()).join(',');
}

void main() {
  int clock() => now += 7;

  SyncDocument? server;
  void sync(_Device d) => server = d.round(server) ?? server;

  setUp(() {
    now = 1000;
    server = null;
  });

  test('a setting changed on the phone reaches the desktop', () {
    final phone = _Device('phone', now: clock);
    final desk = _Device('desk', now: clock);
    phone.local[theme] = 'dark';
    sync(phone);
    sync(desk);
    expect(desk.local[theme], 'dark');
  });

  test('device-local settings never leave the device', () {
    final phone = _Device('phone', now: clock);
    final desk = _Device('desk', now: clock);
    phone.local[pushKey] = 'fcm-token';
    sync(phone);
    sync(desk);
    expect(server?.entries.containsKey(pushKey) ?? false, isFalse);
    expect(desk.local.containsKey(pushKey), isFalse);
  });

  test('a removal is not undone by a device that still has the value', () {
    final phone = _Device('phone', now: clock);
    final desk = _Device('desk', now: clock);
    phone.local[model] = 'llama';
    sync(phone);
    sync(desk);
    phone.local.remove(model);
    sync(phone);
    sync(desk);
    sync(phone);
    expect(desk.local.containsKey(model), isFalse);
    expect(phone.local.containsKey(model), isFalse);
  });

  test('a device joining adopts what is shared and adds what only it has', () {
    final phone = _Device('phone', now: clock);
    final desk = _Device('desk', now: clock);
    phone.local[theme] = 'dark';
    sync(phone);
    desk.local[theme] = 'light';
    desk.local[model] = 'qwen';
    sync(desk);
    sync(phone);
    expect(desk.local[theme], 'dark');
    expect(phone.local[model], 'qwen');
  });

  test('merge and unmerge made offline on two devices converge', () {
    final phone = _Device('phone', now: clock);
    final desk = _Device('desk', now: clock);
    phone.local['m:a|b'] = 'merged|user';
    phone.local['m:b|c'] = 'merged|user';
    sync(phone);
    sync(desk);
    // Both offline from the same snapshot: the desktop unmerges a from b,
    // the phone merges a with c and, later, splits b from c.
    final snapshot = server;
    desk.local['m:a|b'] = 'rejected|user';
    desk.local['m:b|c'] = 'merged|auto';
    final fromDesk = desk.round(snapshot);
    phone.local['m:a|c'] = 'merged|user';
    phone.local['m:b|c'] = 'rejected|user';
    final fromPhone = phone.round(snapshot);
    // The desktop's upload lands first and the phone's overwrites it.
    server = fromDesk;
    server = fromPhone;
    for (var i = 0; i < 3; i++) {
      sync(desk);
      sync(phone);
    }
    expect(desk.synced(), phone.synced());
    expect(desk.local['m:a|b'], 'rejected|user');
    expect(desk.local['m:a|c'], 'merged|user');
    // Both edited b|c; the later edit wins on both devices.
    expect(desk.local['m:b|c'], 'rejected|user');
  });

  test('secrets travel only while the shared switch is on', () {
    final phone = _Device('phone', now: clock);
    final desk = _Device('desk', now: clock);
    phone.local[apiKey] = 'sk-1';
    sync(phone);
    expect(server?.entries.containsKey(apiKey) ?? false, isFalse);

    phone.local[secretsGate] = 'true';
    sync(phone);
    sync(phone);
    expect(server!.entries.containsKey(apiKey), isTrue);
    sync(desk);
    sync(desk);
    expect(desk.local[apiKey], 'sk-1');

    desk.local[secretsGate] = 'false';
    sync(desk);
    sync(phone);
    expect(server!.entries.containsKey(apiKey), isFalse);
    // Turning sync off never deletes the key from a device's keychain.
    expect(phone.local[apiKey], 'sk-1');
    expect(desk.local[apiKey], 'sk-1');
  });

  test('random interleavings with lost updates converge', () {
    for (var seed = 0; seed < 200; seed++) {
      now = 1000;
      final rng = Random(seed);
      final devices = [
        for (final n in ['phone', 'desk', 'tablet']) _Device(n, now: clock),
      ];
      final keys = [
        theme,
        model,
        's:merge.suggest_threshold',
        'm:a|b',
        'm:b|c',
        'c:!room',
      ];
      var shared = server = null as SyncDocument?;
      for (var step = 0; step < 40; step++) {
        final d = devices[rng.nextInt(devices.length)];
        switch (rng.nextInt(3)) {
          case 0:
            final key = keys[rng.nextInt(keys.length)];
            if (rng.nextInt(4) == 0) {
              d.local.remove(key);
            } else {
              d.local[key] = 'v${rng.nextInt(5)}';
            }
          case 1:
            // A round against a stale snapshot whose upload may clobber
            // another device's — the lost-update case account data allows.
            final upload = d.round(rng.nextBool() ? shared : server);
            if (upload != null) server = upload;
          default:
            shared = server;
        }
        now += rng.nextInt(3);
      }
      for (var pass = 0; pass < 4; pass++) {
        for (final d in devices) {
          sync(d);
        }
      }
      for (final d in devices.skip(1)) {
        expect(d.synced(), devices.first.synced(), reason: 'seed $seed');
      }
    }
  });

  group('a value lost on one device', () {
    late _Device phone;
    late _Device desk;
    setUp(() {
      phone = _Device('phone', now: clock);
      desk = _Device('desk', now: clock);
      phone.local[secretsGate] = 'true';
      sync(phone);
      sync(desk);
      phone.local[links] = 'a,b';
      sync(phone);
      sync(desk);
      expect(desk.local[links], 'a,b');
    });

    test('is given back, not deleted everywhere', () {
      phone.local.remove(links);
      phone.lost = {links};
      sync(phone);
      sync(desk);
      expect(phone.local[links], 'a,b');
      expect(desk.local[links], 'a,b');
    });

    test('comes back as another device has edited it since', () {
      desk.local[links] = 'b';
      sync(desk);
      phone.local.remove(links);
      phone.lost = {links};
      sync(phone);
      expect(phone.local[links], 'b');
    });

    test('stays gone when it was removed on another device', () {
      desk.local.remove(links);
      sync(desk);
      phone.local.remove(links);
      phone.lost = {links};
      sync(phone);
      expect(phone.local, isNot(contains(links)));
      sync(desk);
      expect(desk.local, isNot(contains(links)));
    });
  });

  group('a list edited on two devices at once', () {
    late _Device phone;
    late _Device desk;
    void settle() {
      for (var i = 0; i < 3; i++) {
        sync(phone);
        sync(desk);
      }
    }

    setUp(() {
      phone = _Device('phone', now: clock);
      desk = _Device('desk', now: clock);
      phone.local[secretsGate] = 'true';
      phone.local[links] = 'a,b';
      settle();
      expect(desk.local[links], 'a,b');
    });

    test('keeps what each added and drops what each removed', () {
      phone.local[links] = 'a,b,c';
      desk.local[links] = 'b,d';
      settle();
      expect(phone.local[links], 'b,c,d');
      expect(desk.local[links], 'b,c,d');
    });

    test('a removal alone reaches the other device', () {
      phone.local.remove(links);
      settle();
      expect(desk.local, isNot(contains(links)));
      expect(phone.local, isNot(contains(links)));
    });

    test('a device that joins keeps its own', () {
      final tablet = _Device('tablet', now: clock)..local[links] = 'z';
      for (var i = 0; i < 2; i++) {
        sync(tablet);
      }
      settle();
      expect(tablet.local[links], 'a,b,z');
      expect(phone.local[links], 'a,b,z');
    });

    test('a device that joins after a removal keeps its own', () {
      phone.local.remove(links);
      settle();
      final tablet = _Device('tablet', now: clock)..local[links] = 'z';
      sync(tablet);
      sync(tablet);
      expect(tablet.local[links], 'z');
    });
  });

  group('what is over', () {
    late _Device phone;
    late _Device desk;

    setUp(() {
      phone = _Device('phone', now: clock)..local[mark] = '2000';
      desk = _Device('desk', now: clock);
      sync(phone);
      sync(desk);
      expect(desk.local[mark], '2000');
    });

    test('goes everywhere without a removal, and without an upload', () {
      now = 2000;
      // Each device drops its own.
      phone.local.remove(mark);
      expect(phone.round(server), isNull);
      expect(phone.state, isEmpty);
      // Whether or not it already has.
      expect(desk.round(server), isNull);
      expect(desk.state, isEmpty);

      // The next real change leaves it out.
      phone.local[theme] = 'dark';
      sync(phone);
      expect(server!.entries.keys, [theme]);
    });

    test('is not shared by a device that kept it', () {
      now = 2000;
      final tablet = _Device('tablet', now: clock)..local[mark] = '1500';
      expect(tablet.round(null), isNull);
    });

    test('a removal is kept only for its time', () {
      phone.local.remove(mark);
      sync(phone);
      expect(server!.entries[mark]!.value, isNull);
      sync(desk);
      expect(desk.local, isNot(contains(mark)));

      now += 600;
      desk.local[theme] = 'dark';
      sync(desk);
      expect(server!.entries.keys, [theme]);
    });

    test('a build that knows nothing of it does not start a quarrel', () {
      // All such a build does with an entry out of its scope: keep it, and
      // put it back where it is missing.
      var old = server!;
      SyncDocument? oldRound() {
        old = old.merge(server!);
        return old.sameAs(server!) ? null : old;
      }

      now = 2000;
      phone.local
        ..remove(mark)
        ..[theme] = 'dark';
      sync(phone);
      var uploads = 0;
      for (var i = 0; i < 5; i++) {
        for (final round in [
          oldRound,
          () => phone.round(server),
          () => desk.round(server),
        ]) {
          final document = round();
          if (document == null) continue;
          server = document;
          uploads++;
        }
      }
      expect(uploads, 1);
      expect(phone.local, isNot(contains(mark)));
      expect(desk.local[theme], 'dark');
    });
  });
}
