import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/group_photo_editor.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/contact/group_photo.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';

/// Demo data with a say over the group's picture.
class _PhotoRepository extends DemoChatRepository implements GroupPhotoEditor {
  _PhotoRepository({this.allowed = true, this.refuse = false});

  final bool allowed;
  final bool refuse;
  final List<Uint8List?> sets = [];

  @override
  bool canChangeGroupPhoto(String chatId) => allowed;

  @override
  Future<void> setGroupPhoto(String chatId, Uint8List? png) async {
    sets.add(png);
    if (refuse) {
      throw const GroupPhotoRejectedException(ChatNetwork.whatsapp);
    }
  }
}

/// A small real PNG, so the square crop has something to decode.
Future<Uint8List> _png() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 40, 20),
    ui.Paint()..color = const ui.Color(0xFF336699),
  );
  final image = await recorder.endRecording().toImage(40, 20);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  const groupId = DemoChatRepository.kGroupChatId;
  const editButton = ValueKey('group-photo-edit');

  Future<void> pumpInfo(WidgetTester tester, DemoChatRepository repo) async {
    await pumpWeft(
      tester,
      const ContactProfileScreen(chatId: groupId),
      size: const Size(412, 1600),
      repository: repo,
    );
    await tester.pumpAndSettle();
  }

  Chat groupOf(DemoChatRepository repo) => repo.chatForRoom(groupId)!;

  group('group photo controls', () {
    testWidgets('shown to a member whose power level allows it', (
      tester,
    ) async {
      await pumpInfo(tester, _PhotoRepository());
      expect(find.byKey(editButton), findsOneWidget);
      expect(find.byTooltip('Change group photo'), findsOneWidget);
    });

    testWidgets('hidden without the power level', (tester) async {
      await pumpInfo(tester, _PhotoRepository(allowed: false));
      expect(find.byKey(editButton), findsNothing);
    });

    testWidgets('hidden where the repository cannot change it', (tester) async {
      await pumpInfo(tester, DemoChatRepository());
      expect(find.byKey(editButton), findsNothing);
    });

    testWidgets('never on a one-to-one chat', (tester) async {
      final repo = _PhotoRepository();
      final direct = (await repo.watchChats().first).firstWhere(
        (c) => !c.isGroup,
      );
      await pumpWeft(
        tester,
        ContactProfileScreen(chatId: direct.id),
        size: const Size(412, 1600),
        repository: repo,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(editButton), findsNothing);
      expect(find.byKey(const ValueKey('group-leave')), findsNothing);
    });
  });

  group('changing the photo', () {
    Future<void> pumpButton(
      WidgetTester tester,
      _PhotoRepository repo,
      Uint8List? picked,
    ) async {
      await pumpWeft(
        tester,
        Scaffold(
          body: Center(
            child: GroupPhotoButton(
              chat: groupOf(repo),
              pickPhoto: () async => picked,
            ),
          ),
        ),
        size: const Size(412, 800),
        repository: repo,
      );
      await tester.pumpAndSettle();
    }

    Future<void> choose(WidgetTester tester) async {
      await tester.tap(find.byKey(editButton));
      await tester.pumpAndSettle();
      expect(find.text('Everyone in the group sees the new photo.'), findsOne);
      // The crop decodes for real, outside the fake clock.
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('group-photo-choose')));
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
    }

    testWidgets('a picked picture goes up as a square PNG', (tester) async {
      final repo = _PhotoRepository();
      final png = (await tester.runAsync(_png))!;
      await pumpButton(tester, repo, png);
      await choose(tester);

      expect(repo.sets, hasLength(1));
      final sent = repo.sets.single!;
      // PNG signature.
      expect(sent.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
      expect(find.text('Group photo changed'), findsOneWidget);
    });

    testWidgets('backing out of the picker changes nothing', (tester) async {
      final repo = _PhotoRepository();
      await pumpButton(tester, repo, null);
      await choose(tester);
      expect(repo.sets, isEmpty);
    });

    testWidgets('a bridge refusing it says which network', (tester) async {
      final repo = _PhotoRepository(refuse: true);
      final png = (await tester.runAsync(_png))!;
      await pumpButton(tester, repo, png);
      await choose(tester);

      expect(repo.sets, hasLength(1));
      expect(
        find.text('Changed in Sennit, but WhatsApp didn’t take the new photo.'),
        findsOneWidget,
      );
    });
  });

  group('leaving', () {
    testWidgets('a group can be left from its info, after a confirmation', (
      tester,
    ) async {
      final repo = DemoChatRepository();
      await pumpInfo(tester, repo);

      final leave = find.byKey(const ValueKey('group-leave'));
      await tester.scrollUntilVisible(leave, 200);
      await tester.tap(leave);
      await tester.pumpAndSettle();
      expect(find.textContaining('Depending on the network'), findsOneWidget);

      // Cancel keeps it.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(repo.chatForRoom(groupId), isNotNull);

      await tester.tap(leave);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('group-leave-confirm')));
      await tester.pumpAndSettle();
      expect(repo.chatForRoom(groupId), isNull);
    });
  });
}
