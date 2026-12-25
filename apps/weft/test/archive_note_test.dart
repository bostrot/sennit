import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/archive_note.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/services/bridges/lost_sign_ins.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// The note in the inbox about chats that left it for the archive. What it
/// counts is in `archive_returns_test.dart`.
void main() {
  late WeftStores stores;
  setUp(() => stores = WeftStores.inMemory());

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    int count = 12,
    WeftGoldenVariant variant = weftGoldenBaseline,
    Size size = const Size(390, 844),
    WeftDesign design = WeftDesign.current,
    Widget child = const InboxShell(),
  }) async {
    await tester.pumpWidget(const SizedBox());
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          inboxLayoutProvider.overrideWithValue(inboxLayoutOf(design)),
          archiveNoteCountProvider.overrideWith((ref) {
            ref.watch(settingsRevisionProvider);
            return stores.settings.getBool(WeftSettings.archiveNoteClosed)
                ? 0
                : count;
          }),
        ],
        child: child,
      ),
      size: size,
      stores: stores,
      design: design,
      variant: variant,
    );
    return ProviderScope.containerOf(
      tester.element(find.byType(InboxNotes, skipOffstage: false)),
    );
  }

  bool closed() => stores.settings.getBool(WeftSettings.archiveNoteClosed);

  testWidgets('every design shows it, with one chat and with many', (
    tester,
  ) async {
    for (final design in WeftDesign.values) {
      await pump(tester, design: design);
      expect(find.text('12 chats moved to the archive'), findsOneWidget);
      expect(find.textContaining('“Keep chats archived”'), findsOneWidget);
    }
    await pump(tester, count: 1);
    expect(find.text('1 chat moved to the archive'), findsOneWidget);
  });

  testWidgets('draws nothing with nothing to say', (tester) async {
    await pump(tester, count: 0);
    expect(find.byKey(ArchiveNote.showKey), findsNothing);
  });

  testWidgets('closing it is remembered', (tester) async {
    final container = await pump(tester);
    await tester.tap(find.byKey(ArchiveNote.closeKey));
    await tester.pumpAndSettle();

    expect(find.byKey(ArchiveNote.closeKey), findsNothing);
    expect(container.read(showArchivedProvider), isFalse);
    expect(closed(), isTrue);
  });

  testWidgets('Show opens the whole archive and closes it', (tester) async {
    final container = await pump(tester);
    container
        .read(inboxQuickFilterProvider.notifier)
        .toggle(InboxQuickFilter.groups);
    container
        .read(networkFilterProvider.notifier)
        .toggle(container.read(availableNetworksProvider).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ArchiveNote.showKey));
    await tester.pumpAndSettle();

    expect(container.read(showArchivedProvider), isTrue);
    expect(container.read(inboxQuickFilterProvider), isNull);
    expect(container.read(networkFilterProvider), isEmpty);
    expect(closed(), isTrue);
  });

  testWidgets('fits large text, a narrow phone and right to left', (
    tester,
  ) async {
    for (final locale in ['en', 'de', 'zh', 'hi', 'es', 'ar', 'fr', 'pt']) {
      await pump(
        tester,
        variant: WeftGoldenVariant(
          name: locale,
          locale: Locale(locale),
          textScale: 2,
        ),
        size: const Size(320, 700),
        child: const Material(
          child: SingleChildScrollView(child: InboxNotes(onSignIn: _ignore)),
        ),
      );
      expect(tester.takeException(), isNull, reason: locale);
      expect(
        tester.getSize(find.byKey(ArchiveNote.showKey)).height,
        greaterThanOrEqualTo(48),
      );
    }
  });
}

void _ignore(LostSignIn _) {}
