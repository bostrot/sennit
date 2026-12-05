import 'package:flutter_test/flutter_test.dart';

import 'package:weft/data/peer_presence.dart';

/// Whether the person behind a conversation is online, across their accounts.
///
/// Only native Matrix accounts carry presence anyone can trust. A bridge ghost
/// still holds whatever the homeserver derived from its typing before tuwunel
/// stopped doing that — "online, currently active" from months ago, with no
/// timer left to turn it off — and read as presence it lit a permanent dot.
void main() {
  final now = DateTime(2026, 12, 5, 18);

  PresenceReading reading(
    String userId, {
    bool online = false,
    bool active = false,
    DateTime? at,
  }) => (
    userId: userId,
    online: online,
    currentlyActive: active,
    lastActiveAt: at,
  );

  test('nothing known is nothing to show', () {
    expect(mergePresence(const []), isNull);
    expect(mergePresence([reading('@anna:example.org')]), isNull);
  });

  test('a Matrix account that is online is online', () {
    final merged = mergePresence([
      reading('@anna:example.org', online: true, at: now),
    ]);
    expect(merged?.online, isTrue);
    expect(merged?.lastActiveAt, now);
  });

  test('currently active counts as online', () {
    expect(
      mergePresence([reading('@anna:example.org', active: true)])?.online,
      isTrue,
    );
  });

  test('an offline account still says when it was last seen', () {
    final at = now.subtract(const Duration(hours: 3));
    final merged = mergePresence([reading('@anna:example.org', at: at)]);
    expect(merged?.online, isFalse);
    expect(merged?.lastActiveAt, at);
  });

  test("a bridge ghost's leftover presence is ignored", () {
    final stale = now.subtract(const Duration(days: 251));
    for (final ghost in const [
      '@whatsapp_4915112345678:matrix.aachen.dev',
      '@telegram_12345:matrix.aachen.dev',
      '@signal_0b1c2d3e:matrix.aachen.dev',
      '@_discord_12345:example.org',
    ]) {
      expect(
        mergePresence([reading(ghost, online: true, active: true, at: stale)]),
        isNull,
        reason: ghost,
      );
    }
  });

  test('a merged person is online if any of their accounts is', () {
    final merged = mergePresence([
      reading('@anna:example.org', at: now.subtract(const Duration(hours: 5))),
      reading('@anna:other.example', online: true, at: now),
    ]);
    expect(merged?.online, isTrue);
  });

  test('a merged person was last seen on whichever account saw them last', () {
    final earlier = now.subtract(const Duration(days: 2));
    final later = now.subtract(const Duration(minutes: 40));
    final merged = mergePresence([
      reading('@anna:other.example', at: later),
      reading('@anna:example.org', at: earlier),
      reading('@whatsapp_4915112345678:example.org', online: true, at: now),
    ]);
    expect(merged?.online, isFalse, reason: 'the ghost says nothing');
    expect(merged?.lastActiveAt, later);
  });
}
