import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/sennit_features.dart';
import 'package:weft_core/weft_core.dart';

/// The registry is where the shell learns which features this build has.
/// What these pin is the order: settings rows and settings search show
/// registry entries in registry order, at the place the hand-written rows had.
void main() {
  late ProviderContainer container;
  late FeatureRegistry registry;
  late FeatureContext c;

  setUp(() {
    container = ProviderContainer();
    registry = container.read(featureRegistryProvider);
    c = featureContext(container.read);
  });
  tearDown(() => container.dispose());

  test('the build has the registered features, in order', () {
    expect(registry.features.map((f) => f.id), [
      'todo',
      'reply_reminders',
      'greetings',
      'companion',
      'now',
      'tips',
    ]);
  });

  test('reply reminders, then greetings, sit under Notifications', () {
    expect(
      registry
          .settingsEntries(c, section: SettingsSection.notifications)
          .map((e) => e.id),
      ['reply_reminders/settings', 'greetings/settings'],
    );
  });

  test('the companion sits under AI features', () {
    expect(
      registry
          .settingsEntries(c, section: SettingsSection.aiFeatures)
          .map((e) => e.id),
      ['companion/settings'],
    );
  });

  test('Discover sits on the start page', () {
    expect(
      registry
          .settingsEntries(c, section: SettingsSection.start)
          .map((e) => e.id),
      ['tips/discover'],
    );
  });

  test('an entry draws its row, or what stands under its title', () {
    for (final entry in registry.settingsEntries(c)) {
      expect(
        entry.tile != null,
        entry.section == SettingsSection.notifications,
        reason: entry.id,
      );
      expect(
        entry.summary != null,
        entry.section == SettingsSection.start,
        reason: entry.id,
      );
      expect(entry.searchRows, isNotNull, reason: entry.id);
    }
  });
}
