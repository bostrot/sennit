import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/intents.dart';
import 'package:weft/app/link_hold.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/models_screen.dart';
import 'package:weft/services/background/background_work.dart';
import 'package:weft/services/models/model_installer.dart';

/// "X is ready to use" is tapped with the app closed: the link is there before
/// the stores are.
void main() {
  late Completer<WeftStores> opening;
  late WeftStores stores;
  late Directory root;
  late List<WeftLink> opened;
  late void Function(WeftLink link) tap;

  setUp(() {
    stores = WeftStores.inMemory();
    root = Directory.systemTemp.createTempSync('weft-links-');
    opened = [];
  });
  tearDown(() {
    stores.dispose();
    root.deleteSync(recursive: true);
  });

  Future<void> start(WidgetTester tester) {
    // In the test's own zone, or completing it would not reach the pump.
    opening = Completer();
    return tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesBootstrapProvider.overrideWith((ref) => opening.future),
          backgroundWorkProvider.overrideWithValue(BackgroundWork()),
          modelInstallerProvider.overrideWithValue(
            ModelInstaller(rootOverride: root, systemDownloads: false),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          home: _Links(opened: opened, onReady: (open) => tap = open),
        ),
      ),
    );
  }

  testWidgets('the page of a long task waits for the stores', (tester) async {
    await start(tester);
    tap(const OpenTaskLink(LongTaskPage.models));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.byType(ModelsScreen), findsNothing);

    opening.complete(stores);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.byType(ModelsScreen), findsOneWidget);
    expect(find.byType(ErrorWidget), findsNothing);
  });

  testWidgets('the last tap counts, and later ones do not wait', (
    tester,
  ) async {
    await start(tester);
    tap(const OpenTaskLink(LongTaskPage.models));
    tap(const OpenInboxLink());
    expect(opened, isEmpty);

    opening.complete(stores);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(opened.single, isA<OpenInboxLink>());

    tap(const OpenSearchLink(''));
    expect(opened, hasLength(2));
  });

  testWidgets('the update page never waits', (tester) async {
    await start(tester);
    tap(const OpenUpdatesLink());
    expect(opened.single, isA<OpenUpdatesLink>());
  });
}

class _Links extends ConsumerStatefulWidget {
  const _Links({required this.opened, required this.onReady});

  final List<WeftLink> opened;
  final void Function(void Function(WeftLink link) tap) onReady;

  @override
  ConsumerState<_Links> createState() => _LinksState();
}

class _LinksState extends ConsumerState<_Links> {
  late final _hold = LinkHold(ref, _handle);

  @override
  void initState() {
    super.initState();
    widget.onReady(_handle);
  }

  void _handle(WeftLink link) {
    if (_hold.holds(link)) return;
    widget.opened.add(link);
    if (link is! OpenTaskLink) return;
    unawaited(
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const ModelsScreen())),
    );
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}
