import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/services/sms/sms_platform.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_sms/weft_sms.dart';

import 'support/recording_repository.dart';

class _NoHistory extends TimelineSource {
  @override
  List<WeftMessage> get loaded => const [];

  @override
  String get roomId => smsRoomId('7');

  @override
  ChatNetwork get network => ChatNetwork.sms;

  @override
  bool get hasMore => false;

  @override
  Future<int> loadMore({int count = 30}) async => 0;
}

/// One SMS chat on a phone that takes no text.
class _Refusing extends RecordingChatRepository {
  _Refusing(this.refusal) : super(DemoChatRepository());

  final SmsRefusal refusal;

  static final chat = const SmsThread(
    id: '7',
    addresses: ['+441234567890'],
  ).toChat();

  @override
  Stream<List<Chat>> watchChats() => Stream.value([chat]);

  @override
  Future<MergedTimeline> timelineFor(String chatId) async =>
      MergedTimeline(sources: [_NoHistory()]);

  @override
  Future<void> send(String chatId, String body, {ChatNetwork? via}) async =>
      throw SmsSendRefused(refusal);
}

void main() {
  Future<void> send(WidgetTester tester, SmsRefusal refusal) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatRepositoryProvider.overrideWithValue(_Refusing(refusal)),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: ChatView(chatId: _Refusing.chat.id),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'on my way');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
  }

  testWidgets('a text the phone cannot store says so and keeps its words', (
    tester,
  ) async {
    await send(tester, SmsRefusal.notStored);

    expect(
      find.text('Not sent. The phone could not save this text.'),
      findsOneWidget,
    );
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller!.text,
      'on my way',
    );
  });

  testWidgets('a no to the phone permission says why nothing goes out', (
    tester,
  ) async {
    await send(tester, SmsRefusal.fromCode('phone_state'));

    expect(find.textContaining('has the “Phone” permission'), findsOneWidget);
  });
}
