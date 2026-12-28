import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_store/src/index_key.dart';

class _SlowStorage extends FlutterSecureStorage {
  final answer = Completer<String?>();
  int asked = 0;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    asked++;
    return answer.future;
  }
}

class _OptionsStorage extends FlutterSecureStorage {
  final seen = <Map<String, String>>[];

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    seen.addAll([aOptions!.params, iOptions!.params, mOptions!.params]);
    return null;
  }
}

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('a new key is 256 bits and never the same', () {
    final keys = {for (var i = 0; i < 100; i++) newIndexKey()};
    expect(keys, hasLength(100));
    expect(keys, everyElement(predicate(isIndexKey)));
    expect(isIndexKey(null), isFalse);
    expect(isIndexKey('Data has been reset'), isFalse);
  });

  test('asked again before it answered, the key store is asked once', () async {
    final storage = _SlowStorage();
    final first = KeychainIndexKeys(storage: storage).read();
    // Another attempt to open, after the first gave up waiting.
    final second = KeychainIndexKeys(storage: storage).read();
    storage.answer.complete('a' * 64);
    expect(await first, 'a' * 64);
    expect(await second, 'a' * 64);
    expect(storage.asked, 1);
    await KeychainIndexKeys(storage: storage).read();
    expect(storage.asked, 2);
  });

  test('the key has an Android area of its own that a failed read does not '
      'erase, and is readable while an unlocked-once Apple device is '
      'locked', () async {
    final storage = _OptionsStorage();
    await KeychainIndexKeys(storage: storage).read();
    final [android, ios, mac] = storage.seen;
    expect(android['resetOnError'], 'false');
    expect(android['storageNamespace'], 'sennit_index');
    expect(ios['accessibility'], 'first_unlock');
    expect(mac['accessibility'], 'first_unlock');
  });
}
