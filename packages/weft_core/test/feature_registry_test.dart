import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_core/weft_core.dart';
import 'package:weft_domain/weft_domain.dart';

/// A feature that records what the registry asked of it.
class _Recorder extends SennitFeature {
  _Recorder(
    this.id,
    this.log, {
    this.entries = const [],
    this.featureRoutes = const [],
    this.places = const [],
    this.failSignIn = false,
  });

  @override
  final String id;
  final List<String> log;
  final List<SettingsEntry> entries;
  final List<FeatureRoute> featureRoutes;
  final bool failSignIn;
  final List<HomePlace> places;

  @override
  List<SettingsEntry> settingsEntries(FeatureContext c) => entries;

  @override
  List<FeatureRoute> routes(FeatureContext c) => featureRoutes;

  @override
  List<HomePlace> homePlaces(FeatureContext c) => places;

  @override
  Future<void> onSignedIn(FeatureContext c) async {
    log.add('$id in');
    if (failSignIn) throw StateError('$id failed');
  }

  @override
  Future<void> onSignedOut(FeatureContext c) async => log.add('$id out');

  @override
  void onChats(FeatureContext c, List<Chat> chats) =>
      log.add('$id chats ${chats.length}');
}

class _Bare extends SennitFeature {
  const _Bare();

  @override
  String get id => 'bare';
}

SettingsEntry _entry(String id, SettingsSection section) => SettingsEntry(
  id: id,
  section: section,
  icon: const IconData(0),
  title: (_) => id,
  page: (_) => const SizedBox(),
);

void main() {
  final container = ProviderContainer();
  tearDownAll(container.dispose);

  FeatureContext contextFor(FeatureRegistry registry) =>
      FeatureContext(read: container.read, events: registry.events);

  test('a registry of one feature', () {
    final registry = FeatureRegistry(const [_Bare()]);
    final c = contextFor(registry);

    expect(registry.features.map((f) => f.id), ['bare']);
    expect(registry['bare'], isA<_Bare>());
    expect(registry['missing'], isNull);
    expect(registry.settingsEntries(c), isEmpty);
    expect(registry.inboxActions(c), isEmpty);
    expect(registry.route(c, 'bare/anything'), isNull);
  });

  test('two features with one id are refused', () {
    expect(
      () => FeatureRegistry(const [_Bare(), _Bare()]),
      throwsArgumentError,
    );
  });

  test('settings entries keep registry order and filter by section', () {
    final log = <String>[];
    final registry = FeatureRegistry([
      _Recorder(
        'a',
        log,
        entries: [
          _entry('a/n', SettingsSection.notifications),
          _entry('a/ai', SettingsSection.aiFeatures),
        ],
      ),
      _Recorder(
        'b',
        log,
        entries: [_entry('b/n', SettingsSection.notifications)],
      ),
    ]);
    final c = contextFor(registry);

    expect(registry.settingsEntries(c).map((e) => e.id), [
      'a/n',
      'a/ai',
      'b/n',
    ]);
    expect(
      registry
          .settingsEntries(c, section: SettingsSection.notifications)
          .map((e) => e.id),
      ['a/n', 'b/n'],
    );
    expect(
      registry
          .settingsEntries(c, section: SettingsSection.aiFeatures)
          .map((e) => e.id),
      ['a/ai'],
    );
  });

  test('a place beside the chats is found by its id', () {
    final place = HomePlace(
      id: 'a',
      icon: const IconData(0),
      label: (_) => 'A',
      page: (_) => const SizedBox(),
    );
    final registry = FeatureRegistry([
      const _Bare(),
      _Recorder('a', [], places: [place]),
    ]);

    expect(registry.homePlace(contextFor(registry), 'a'), same(place));
    expect(registry.homePlace(contextFor(registry), 'bare'), isNull);
  });

  test('a route is found by name', () {
    final route = FeatureRoute(
      name: 'a/list',
      builder: (_) => const SizedBox(),
    );
    final registry = FeatureRegistry([
      _Recorder('a', [], featureRoutes: [route]),
    ]);

    expect(registry.route(contextFor(registry), 'a/list'), same(route));
  });

  test(
    'the chat list reaches every feature in order, then the events',
    () async {
      final log = <String>[];
      final registry = FeatureRegistry([
        _Recorder('a', log),
        _Recorder('b', log),
      ]);
      final events = <AppEvent>[];
      final sub = registry.events.stream.listen(events.add);

      registry.onChats(contextFor(registry), const []);
      await pumpEventQueue();

      expect(log, ['a chats 0', 'b chats 0']);
      expect(events.single, isA<ChatsChanged>());
      await sub.cancel();
    },
  );

  test('sign-in and sign-out reach every feature, and say so', () async {
    final log = <String>[];
    final registry = FeatureRegistry([
      _Recorder('a', log),
      _Recorder('b', log),
    ]);
    final events = registry.events.stream.toList();

    final c = contextFor(registry);
    await registry.onSignedIn(c);
    await registry.onSignedOut(c);
    await registry.events.close();

    expect(log, ['a in', 'b in', 'a out', 'b out']);
    expect(await events, [isA<SignedIn>(), isA<SignedOut>()]);
  });

  test('one failing hook is reported and stops no other', () async {
    final log = <String>[];
    final registry = FeatureRegistry([
      _Recorder('a', log, failSignIn: true),
      _Recorder('b', log),
    ]);
    final errors = <Object>[];

    await runZonedGuarded(
      () => registry.onSignedIn(contextFor(registry)),
      (error, _) => errors.add(error),
    );

    expect(log, ['a in', 'b in']);
    expect(errors.single, isA<StateError>());
  });

  test('a closed event stream drops what is emitted', () async {
    final events = AppEvents();
    await events.close();
    events.emit(const SignedOut());
  });

  test('on<T> sees only its own kind', () async {
    final events = AppEvents();
    final signedOut = events.on<SignedOut>().toList();

    events
      ..emit(const SignedIn())
      ..emit(const SignedOut());
    await events.close();

    expect(await signedOut, [isA<SignedOut>()]);
  });
}
