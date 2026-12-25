@Tags(['preview'])
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/design_strings.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/now_ai_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/calendar/calendar_screen.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/inbox/home_tabs.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/settings/appearance_sheet.dart';
import 'package:weft/features/todo/todo_screen.dart';
import 'package:weft/services/agenda/native_calendar.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/now/now_context.dart';
import 'package:weft/services/todo/todo_item.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import '../support/companion_fixtures.dart';
import '../support/fake_native_calendar.dart';
import '../support/golden_harness.dart';
import '../support/now_fixtures.dart';
import '../support/todo_fixtures.dart';

/// Renders the README's pictures: every design on the same phone with the
/// same invented chats.
///
///   WEFT_README_DIR=/somewhere flutter test \
///     test/tools/readme_screenshots_test.dart --run-skipped
///
/// Writes PNGs. `docs/images` holds them as WebP, which is a fraction of the
/// size:
///
///   for f in /somewhere/*.png; do
///     cwebp -q 84 -alpha_q 100 -m 6 "$f" \
///       -o docs/images/"$(basename "$f" .png)".webp
///   done
void main() {
  final out = Platform.environment['WEFT_README_DIR'];

  setUpAll(() async {
    await loadGoldenFonts();
    // As in `marketing_screenshots_test.dart`: only a Mac has this face.
    final emoji = File('/System/Library/Fonts/Apple Color Emoji.ttc');
    if (!emoji.existsSync()) return;
    for (final family in ['Roboto', _emoji]) {
      await (FontLoader(
            family,
          )..addFont(Future.value(emoji.readAsBytesSync().buffer.asByteData())))
          .load();
    }
  });

  Future<void> shoot(
    WidgetTester tester,
    String name,
    Widget screen, {
    required WeftDesign design,
    WeftThemeMode mode = WeftThemeMode.light,
    Future<void> Function()? then,
    Map<String, Uint8List> pictures = const {},

    /// A window of this size without a frame, instead of the phone.
    Size? window,
  }) async {
    final size = window ?? _phone;
    if (out == null) return;
    // Room for the status bar and the home indicator the frame draws.
    if (window == null) {
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 22);
      tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 22);
    }
    // The test binding paints every shadow as a solid black box.
    debugDisableShadows = false;
    try {
      final stores = _stores();
      stores.settings
        ..setString(WeftSettings.design, design.id)
        ..setString(WeftSettings.themeMode, mode.name);
      addTearDown(stores.dispose);
      final repository = _ReadmeRepository(pictures);
      addTearDown(repository.dispose);
      await pumpWeft(
        tester,
        ProviderScope(
          overrides: [
            inboxLayoutProvider.overrideWithValue(inboxLayoutOf(design)),
            homeTabProvider.overrideWith(HomeTabNotifier.new),
            // What a model said, without one.
            nowAssistProvider.overrideWithBuild((ref, _) => _assist),
            nowFoundProvider.overrideWith((ref, _) async => _found),
          ],
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(devicePixelRatio: _scale),
              child: Theme(
                data: _withEmoji(Theme.of(context)),
                child: WeftDesignStringsScope(
                  strings: weftDesignStringsFrom(context.l10n),
                  child: screen,
                ),
              ),
            ),
          ),
        ),
        size: size,
        mode: mode,
        design: design,
        stores: stores,
        repository: repository,
        nativeCalendar: FakeNativeCalendar(
          calendars: _calendars,
          events: _events(),
        ),
      );
      await then?.call();
      await tester.pumpAndSettle();
      // Pictures decode on the engine's own time.
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();
      }
      // The whole view, so that a sheet over the screen is in the picture.
      final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
      await tester.runAsync(() async {
        final shot = await layer.toImage(
          Offset.zero & size,
          pixelRatio: _scale,
        );
        final framed = window != null
            ? shot
            : await _frame(shot, dark: mode == WeftThemeMode.dark);
        final bytes = await framed.toByteData(format: ui.ImageByteFormat.png);
        File('$out/$name.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    } finally {
      debugDisableShadows = true;
    }
  }

  Future<void> openTab(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  for (final design in WeftDesign.values) {
    final id = design == WeftDesign.current ? 'classic' : design.name;
    final now = design == WeftDesign.now;

    testWidgets('$id chats', (tester) async {
      await shoot(
        tester,
        '$id-chats',
        const InboxShell(),
        design: design,
        then: now ? () => openTab(tester, 'Chats') : null,
      );
    });
    testWidgets('$id chat', (tester) async {
      await shoot(
        tester,
        '$id-chat',
        const ChatView(chatId: _noraId),
        design: design,
      );
    });
    testWidgets('$id todos', (tester) async {
      await shoot(tester, '$id-todos', const TodoScreen(), design: design);
    });
  }

  const now = WeftDesign.now;

  for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
    final suffix = mode == WeftThemeMode.dark ? '-dark' : '';
    testWidgets('now start ${mode.name}', (tester) async {
      await shoot(
        tester,
        'now-start$suffix',
        const InboxShell(),
        design: now,
        mode: mode,
      );
    });
  }

  testWidgets('now desktop', (tester) async {
    await shoot(
      tester,
      'now-desktop',
      const InboxShell(),
      design: now,
      window: const Size(1200, 772),
      then: () async {
        await openTab(tester, 'Chats');
        await openTab(tester, 'Nora Lind');
      },
    );
  });

  testWidgets('now ai', (tester) async {
    await shoot(tester, 'now-ai', const CompanionChatScreen(), design: now);
  });

  testWidgets('now appearance', (tester) async {
    await shoot(
      tester,
      'now-appearance',
      const InboxShell(),
      design: now,
      then: () async {
        showAppearanceSheet(tester.element(find.byType(HomeTabs))).ignore();
        await tester.pumpAndSettle();
      },
    );
  });

  testWidgets('now calendar dark', (tester) async {
    await shoot(
      tester,
      'now-calendar-dark',
      CalendarScreen(initialDay: todoNow, today: todoNow),
      design: now,
      mode: WeftThemeMode.dark,
    );
  });

  testWidgets('now photos dark', (tester) async {
    if (out == null) return;
    late final Map<String, Uint8List> pictures;
    await tester.runAsync(() async {
      pictures = {
        r'$ridge': await _paint(_ridge),
        r'$lake': await _paint(_lake),
        r'$harbour': await _paint(_harbour),
      };
    });
    await shoot(
      tester,
      'now-photos-dark',
      const ChatView(chatId: _hikeId),
      design: now,
      mode: WeftThemeMode.dark,
      pictures: pictures,
    );
  });
}

const _phone = Size(390, 844);
const _scale = 2.0;
const _emoji = 'ReadmeEmoji';

ThemeData _withEmoji(ThemeData theme) => theme.copyWith(
  textTheme: theme.textTheme.apply(fontFamilyFallback: [_emoji]),
  primaryTextTheme: theme.primaryTextTheme.apply(fontFamilyFallback: [_emoji]),
);

/// [shot] on a phone: a bezel with a light rim, which is there on a white page
/// and on a black one, and nothing around it.
Future<ui.Image> _frame(ui.Image shot, {required bool dark}) {
  const bezel = 9.0;
  const radius = Radius.circular(46);
  final size = Size(_phone.width + 2 * bezel, _phone.height + 2 * bezel);
  final screen = const Offset(bezel, bezel) & _phone;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(_scale);
  final body = RRect.fromRectAndRadius(
    Offset.zero & size,
    const Radius.circular(54),
  );
  canvas
    ..drawRRect(body, Paint()..color = const Color(0xFF8A8A96))
    ..drawRRect(body.deflate(1.5), Paint()..color = const Color(0xFF17171C))
    ..save()
    ..clipRRect(RRect.fromRectAndRadius(screen, radius))
    ..drawImageRect(
      shot,
      Offset.zero & Size(shot.width.toDouble(), shot.height.toDouble()),
      screen,
      Paint(),
    )
    ..restore();
  final ink = dark ? Colors.white : const Color(0xFF17171C);
  void write(String text, TextStyle style, double centre) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(
      canvas,
      Offset(centre - painter.width / 2, bezel + 25 - painter.height / 2),
    );
  }

  write(
    '16:42',
    TextStyle(
      fontFamily: 'Roboto',
      fontWeight: FontWeight.w700,
      fontSize: 15,
      color: ink,
    ),
    bezel + 48,
  );
  for (final (i, icon) in [
    Icons.signal_cellular_alt_rounded,
    Icons.wifi_rounded,
    Icons.battery_full_rounded,
  ].indexed) {
    write(
      String.fromCharCode(icon.codePoint),
      TextStyle(fontFamily: 'MaterialIcons', fontSize: 16, color: ink),
      bezel + _phone.width - 74 + i * 19,
    );
  }
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(size.width / 2, bezel + _phone.height - 9),
        width: 128,
        height: 4.5,
      ),
      const Radius.circular(3),
    ),
    Paint()..color = ink.withValues(alpha: 0.8),
  );
  return recorder.endRecording().toImage(
    (size.width * _scale).round(),
    (size.height * _scale).round(),
  );
}

// ------------------------------------------------------------- invented people

const _noraId = 'merged:nora';
const _noraSignal = '!nora_sg:example.org';
const _noraWhatsApp = '!nora_wa:example.org';
const _hikeId = '!hike:example.org';

const _assist = NowAssist(
  help: NowHelp(NowHelpState.done, ['Sure, take it!', 'Let me look for it']),
  groups: [],
);

final _found = NowFound(
  chatId: '!sofia:example.org',
  chatTitle: 'Sofia Brandt',
  text: 'The tent is in the attic, behind the skis',
  at: nowClock.subtract(const Duration(days: 7)),
);

WeftMessage _line(
  String roomId,
  ChatNetwork network,
  String sender,
  String body,
  int minutesAgo, {
  bool own = false,
  String? id,
  MessageKind kind = MessageKind.text,
  List<ReactionTally> reactions = const [],
}) => WeftMessage(
  eventId: id ?? '\$$roomId-$minutesAgo',
  roomId: roomId,
  network: network,
  senderId: own ? '@me:example.org' : '@${sender.toLowerCase()}:example.org',
  senderName: own ? 'You' : sender,
  timestamp: nowClock.subtract(Duration(minutes: minutesAgo)),
  kind: kind,
  isOwn: own,
  body: body,
  attachmentUrl: kind == MessageKind.text ? null : 'mxc://example.org/$id',
  mediaWidth: kind == MessageKind.text ? null : 400,
  mediaHeight: kind == MessageKind.text ? null : 225,
  deliveryState: own ? DeliveryState.read : null,
  reactions: reactions,
);

/// One person on two networks.
final _nora = [
  for (final (network, room, body, ago, own) in [
    (
      ChatNetwork.whatsapp,
      _noraWhatsApp,
      'Emil turns 30 on Sunday. Are you in for a surprise?',
      190,
      false,
    ),
    (
      ChatNetwork.whatsapp,
      _noraWhatsApp,
      'Of course! What is the plan?',
      184,
      true,
    ),
    (
      ChatNetwork.whatsapp,
      _noraWhatsApp,
      'Picnic by the lake at three. Theo brings the blankets 🧺',
      180,
      false,
    ),
    (
      ChatNetwork.whatsapp,
      _noraWhatsApp,
      'Then I will take care of the music',
      171,
      true,
    ),
    (
      ChatNetwork.signal,
      _noraSignal,
      'Here now, so Emil won’t see it 😄',
      24,
      false,
    ),
    (ChatNetwork.signal, _noraSignal, 'Good thinking', 22, true),
    (
      ChatNetwork.signal,
      _noraSignal,
      'Which cake should I order for Emil?',
      20,
      false,
    ),
  ])
    _line(room, network, 'Nora Lind', body, ago, own: own),
];

final _hike = [
  _line(_hikeId, ChatNetwork.matrix, 'Lena', 'Made it to the top!', 74),
  _line(
    _hikeId,
    ChatNetwork.matrix,
    'Lena',
    'IMG_4021.HEIC',
    73,
    id: r'$ridge',
    kind: MessageKind.image,
  ),
  _line(
    _hikeId,
    ChatNetwork.matrix,
    'You',
    'What a view. I am coming along next time',
    66,
    own: true,
  ),
  _line(
    _hikeId,
    ChatNetwork.matrix,
    'Jonas',
    'evening-swim.mp4',
    58,
    id: r'$lake',
    kind: MessageKind.video,
  ),
  _line(
    _hikeId,
    ChatNetwork.matrix,
    'Jonas',
    'The hut is booked until Sunday',
    55,
  ),
];

List<Chat> _chats() => [
  Chat(
    id: _noraId,
    title: 'Nora Lind',
    pinned: true,
    unreadCount: 2,
    sources: const [
      ChatSource(roomId: _noraSignal, network: ChatNetwork.signal),
      ChatSource(roomId: _noraWhatsApp, network: ChatNetwork.whatsapp),
    ],
    lastMessage: _nora.last,
  ),
  nowChat(
    'theo',
    'Theo Falk',
    'Are you coming to the climbing hall on Friday?',
    ago: const Duration(minutes: 35),
    network: ChatNetwork.telegram,
    pinned: true,
  ),
  Chat(
    id: _hikeId,
    title: 'Hiking group',
    isGroup: true,
    pinned: true,
    unreadCount: 3,
    sources: const [ChatSource(roomId: _hikeId, network: ChatNetwork.matrix)],
    lastMessage: _hike.last,
  ),
  nowChat(
    'ida',
    'Ida Holm',
    'Can you lend me your tent in September?',
    ago: const Duration(hours: 2),
    network: ChatNetwork.whatsapp,
  ),
  nowChat(
    'choir',
    'Choir',
    'Rehearsal moved to 18:30',
    ago: const Duration(hours: 3),
    network: ChatNetwork.whatsapp,
    sender: 'Mila',
    group: true,
    unread: 8,
  ),
  nowChat(
    'sofia',
    'Sofia Brandt',
    'Thanks, the photos are great',
    ago: const Duration(hours: 6),
    network: ChatNetwork.instagram,
    unread: 0,
  ),
  nowChat(
    'emil',
    'Emil Haug',
    'See you on Sunday!',
    ago: const Duration(days: 1),
    own: true,
    unread: 0,
  ),
  nowChat(
    'else',
    'Else Winter',
    'The parcel is here',
    ago: const Duration(days: 1, hours: 3),
    network: ChatNetwork.sms,
    unread: 0,
  ),
  nowChat(
    'jonas',
    'Jonas Weber',
    'I will bring the stove',
    ago: const Duration(days: 2),
    network: ChatNetwork.telegram,
    unread: 0,
  ),
  nowChat(
    'mila',
    'Mila Roth',
    'Good luck tomorrow',
    ago: const Duration(days: 3),
    own: true,
    unread: 0,
  ),
];

class _ReadmeRepository extends DemoChatRepository {
  _ReadmeRepository(this.pictures) : super(uploadTick: Duration.zero);

  /// The encoded picture for each event id.
  final Map<String, Uint8List> pictures;
  final List<Chat> _all = _chats();

  @override
  Stream<List<Chat>> watchChats() => Stream.value(_all);

  @override
  Chat? chatForRoom(String roomId) =>
      _all.where((chat) => chat.roomIds.contains(roomId)).firstOrNull;

  @override
  List<WeftMessage> historyFor(ChatSource source, String title) => [
    for (final message in [..._nora, ..._hike])
      if (message.roomId == source.roomId) message,
  ];

  @override
  Future<MergedTimeline> timelineFor(String chatId) async {
    final chat = _all.firstWhere((chat) => chat.id == chatId);
    return MergedTimeline(
      sources: [
        for (final source in chat.sources)
          InMemoryTimelineSource(
            roomId: source.roomId,
            network: source.network,
            pageSize: 100,
            history: historyFor(source, chat.title),
          ),
      ],
    );
  }

  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) async => pictures[eventId];
}

WeftStores _stores() {
  var minute = 0;
  TodoItem todo(
    String id,
    String title, {
    int? difficulty,
    int? due,
    String? chatId,
    String? chatTitle,
  }) => TodoItem(
    id: id,
    title: title,
    createdAt: todoNow.subtract(Duration(days: 1, minutes: minute++)),
    difficulty: difficulty,
    due: due == null ? null : todoDay(due),
    chatId: chatId,
    chatTitle: chatTitle,
    fromAi: chatId != null,
  );
  final stores = todoStores(
    items: [
      todo(
        'cake',
        'Tell Nora which cake to order',
        difficulty: 1,
        due: 0,
        chatId: _noraId,
        chatTitle: 'Nora Lind',
      ),
      todo('music', 'Put together music for the picnic', difficulty: 2, due: 1),
      todo(
        'tent',
        'Look for the tent for Ida',
        difficulty: 2,
        due: 6,
        chatId: '!ida:example.org',
        chatTitle: 'Ida Holm',
      ),
      todo(
        'songs',
        'Pick three songs for the summer concert',
        difficulty: 2,
        chatId: '!choir:example.org',
        chatTitle: 'Choir',
      ),
      todo('attic', 'Clear out the attic', difficulty: 3),
      todo('bulbs', 'Buy light bulbs', difficulty: 1),
    ],
  );
  stores.settings
    ..setString(WeftSettings.llmBaseUrl, 'http://localhost:11434/v1')
    ..setString(WeftSettings.llmModel, 'demo')
    ..setBool(kCompanionEnabledKey, value: true)
    ..setInt(kCompanionReadKey, nowClock.millisecondsSinceEpoch);
  CompanionMessage said(int minutesAgo, String text, {bool ai = false}) =>
      CompanionMessage(
        id: 'c$minutesAgo',
        fromCompanion: ai,
        text: text,
        at: nowClock.subtract(Duration(minutes: minutesAgo)),
      );
  storeCompanionConversation(stores, [
    said(16, 'I need ideas for a picnic with eight people. Two are vegetarian'),
    said(
      15,
      'Nice! These travel well and nobody misses out:\n\n'
      '• Tomato and feta quiche, cut into squares\n'
      '• Flatbread with hummus and grilled peppers\n'
      '• Potato salad without mayonnaise\n'
      '• Melon and mint',
      ai: true,
    ),
    said(12, 'Quiche it is. How many for eight?'),
    said(
      11,
      'Two trays of 28 cm give everyone two pieces. You can bake them the '
      'evening before, they are good cold.',
      ai: true,
    ),
    said(9, 'Great, and for the way there?'),
    said(
      8,
      'Leave them in the trays, wrap a towel around them and put a cool pack '
      'on top. Shall we do the shopping list next?',
      ai: true,
    ),
  ]);
  return stores;
}

const _calendars = [
  DeviceCalendarInfo(id: 'home', name: 'Home', colorHex: '#2E7D32'),
  DeviceCalendarInfo(id: 'work', name: 'Work', colorHex: '#3949AB'),
  DeviceCalendarInfo(id: 'friends', name: 'Friends', colorHex: '#C2185B'),
  DeviceCalendarInfo(id: 'sport', name: 'Sport', colorHex: '#F57C00'),
];

List<DeviceEvent> _events() {
  var next = 0;
  DeviceEvent at(String calendar, String title, int day, int hour) {
    final start = DateTime(2026, 8, day, hour);
    return DeviceEvent(
      id: 'e${next++}',
      calendarId: calendar,
      title: title,
      start: start,
      end: start.add(const Duration(hours: 1)),
    );
  }

  return [
    for (final monday in [3, 10, 17, 24, 31]) at('work', 'Stand-up', monday, 9),
    for (final friday in [7, 14, 21, 28]) at('sport', 'Climbing', friday, 18),
    for (final wednesday in [5, 12, 19, 26])
      at('friends', 'Choir', wednesday, 19),
    at('home', 'Dentist', 4, 11),
    at('friends', 'Lunch with Ida', 6, 12),
    at('home', 'Market', 8, 10),
    at('work', 'Workshop', 11, 13),
    at('work', 'Review', 13, 15),
    at('home', 'Tidy the attic', 15, 11),
    at('friends', 'Dinner', 15, 19),
    at('friends', 'Picnic', 16, 15),
    at('work', 'Planning', 18, 10),
    at('home', 'Parents visit', 20, 17),
    at('friends', 'Concert', 22, 20),
    DeviceEvent(
      id: 'hut',
      calendarId: 'sport',
      title: 'Hut weekend',
      start: DateTime(2026, 8, 28),
      end: DateTime(2026, 8, 31),
      allDay: true,
    ),
  ];
}

/// Paints a 16:9 picture and encodes it as a PNG.
///
/// Drawn rather than shipped: the repository holds no photographs, and a
/// painted one has no licence to track and no bytes to keep in git. Must run
/// under [WidgetTester.runAsync], because encoding happens on the engine's
/// time.
Future<Uint8List> _paint(void Function(Canvas canvas, Size size) scene) async {
  const size = Size(1200, 675);
  final recorder = ui.PictureRecorder();
  scene(Canvas(recorder, Offset.zero & size), size);
  final image = await recorder.endRecording().toImage(
    size.width.round(),
    size.height.round(),
  );
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

Paint _vertical(Rect rect, List<Color> colors, [List<double>? stops]) => Paint()
  ..shader = ui.Gradient.linear(
    rect.topCenter,
    rect.bottomCenter,
    colors,
    stops ?? [for (var i = 0; i < colors.length; i++) i / (colors.length - 1)],
  );

/// A band of hills across the picture, its crest a sum of two sines.
Path _hills(
  Size size, {
  required double base,
  required double height,
  required double waves,
  double phase = 0,
}) {
  final path = Path()..moveTo(0, size.height);
  for (var x = 0.0; x <= size.width; x += 6) {
    final t = x / size.width * math.pi * 2;
    final crest =
        math.sin(t * waves + phase) * 0.6 +
        math.sin(t * waves * 2.3 + phase * 1.7) * 0.4;
    path.lineTo(x, base - height * (0.5 + 0.5 * crest));
  }
  return path
    ..lineTo(size.width, size.height)
    ..close();
}

/// Streaks of light on water under a sun or moon at [centre].
void _glitter(Canvas canvas, Offset centre, double depth, Color color) {
  final random = math.Random(7);
  for (var i = 0; i < 46; i++) {
    final t = random.nextDouble();
    final spread = 30 + t * 190;
    final width = 24 + random.nextDouble() * 70;
    final x = centre.dx + (random.nextDouble() - 0.5) * spread;
    final y = centre.dy + 6 + t * depth;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(x, y), width: width, height: 3 + t * 3),
        const Radius.circular(3),
      ),
      Paint()..color = color.withValues(alpha: 0.75 - t * 0.45),
    );
  }
}

void _sailboat(Canvas canvas, Offset at, double scale, Color color) {
  final paint = Paint()..color = color;
  canvas.drawPath(
    Path()
      ..moveTo(at.dx - 34 * scale, at.dy)
      ..lineTo(at.dx + 34 * scale, at.dy)
      ..lineTo(at.dx + 24 * scale, at.dy + 12 * scale)
      ..lineTo(at.dx - 26 * scale, at.dy + 12 * scale)
      ..close(),
    paint,
  );
  canvas.drawRect(
    Rect.fromLTWH(
      at.dx - 1.5 * scale,
      at.dy - 84 * scale,
      3 * scale,
      84 * scale,
    ),
    paint,
  );
  canvas.drawPath(
    Path()
      ..moveTo(at.dx + 4 * scale, at.dy - 82 * scale)
      ..lineTo(at.dx + 34 * scale, at.dy - 8 * scale)
      ..lineTo(at.dx + 4 * scale, at.dy - 8 * scale)
      ..close(),
    paint,
  );
  canvas.drawPath(
    Path()
      ..moveTo(at.dx - 4 * scale, at.dy - 70 * scale)
      ..lineTo(at.dx - 26 * scale, at.dy - 8 * scale)
      ..lineTo(at.dx - 4 * scale, at.dy - 8 * scale)
      ..close(),
    paint,
  );
}

/// Sunrise over a harbour: a low sun, a headland and two boats at anchor.
void _harbour(Canvas canvas, Size size) {
  final horizon = size.height * 0.6;
  final sky = Rect.fromLTWH(0, 0, size.width, horizon);
  final sea = Rect.fromLTWH(0, horizon, size.width, size.height - horizon);
  canvas.drawRect(
    sky,
    _vertical(sky, const [
      Color(0xFF30477E),
      Color(0xFF8E6FA3),
      Color(0xFFF29B7B),
      Color(0xFFFFD9A0),
    ]),
  );
  final sun = Offset(size.width * 0.64, horizon - 26);
  canvas.drawCircle(
    sun,
    230,
    Paint()
      ..shader = ui.Gradient.radial(sun, 230, const [
        Color(0xB3FFF1C9),
        Color(0x00FFF1C9),
      ]),
  );
  canvas.drawCircle(sun, 44, Paint()..color = const Color(0xFFFFF6DC));
  canvas.save();
  canvas.clipRect(sky);
  canvas.drawPath(
    _hills(size, base: horizon + 40, height: 120, waves: 1.1, phase: 2.4),
    Paint()..color = const Color(0xFF6B5A8C),
  );
  canvas.restore();
  canvas.drawRect(
    sea,
    _vertical(sea, const [
      Color(0xFFE9A77F),
      Color(0xFF7A6A9C),
      Color(0xFF2B3A68),
    ]),
  );
  _glitter(
    canvas,
    Offset(sun.dx, horizon),
    size.height - horizon - 30,
    const Color(0xFFFFE9BE),
  );
  _sailboat(
    canvas,
    Offset(size.width * 0.27, horizon + 96),
    1.5,
    const Color(0xFF1D2547),
  );
  _sailboat(
    canvas,
    Offset(size.width * 0.45, horizon + 38),
    0.8,
    const Color(0xFF2A3059),
  );
  // The quay the picture was taken from.
  canvas.drawRect(
    Rect.fromLTWH(0, size.height - 46, size.width, 46),
    Paint()..color = const Color(0xFF141A36),
  );
  for (final x in [0.12, 0.52, 0.9]) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width * x, size.height - 78, 22, 34),
        const Radius.circular(6),
      ),
      Paint()..color = const Color(0xFF141A36),
    );
  }
}

/// Mountain ridges at midday, each one paler than the one in front of it.
void _ridge(Canvas canvas, Size size) {
  final frame = Offset.zero & size;
  canvas.drawRect(
    frame,
    _vertical(frame, const [
      Color(0xFF3F8FD6),
      Color(0xFF9CCBEF),
      Color(0xFFE8F3FA),
    ]),
  );
  final cloud = Paint()..color = const Color(0xE6FFFFFF);
  for (final (x, y, scale) in [
    (0.2, 0.2, 1.0),
    (0.7, 0.13, 1.3),
    (0.9, 0.3, 0.7),
  ]) {
    final at = Offset(size.width * x, size.height * y);
    canvas.drawOval(
      Rect.fromCenter(center: at, width: 190 * scale, height: 44 * scale),
      cloud,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: at.translate(-30 * scale, -20 * scale),
        width: 96 * scale,
        height: 52 * scale,
      ),
      cloud,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: at.translate(34 * scale, -14 * scale),
        width: 80 * scale,
        height: 40 * scale,
      ),
      cloud,
    );
  }
  const ridges = [
    (0.62, 250.0, 1.3, 0.4, Color(0xFFAFC6DE)),
    (0.74, 230.0, 1.7, 2.1, Color(0xFF7F9FC4)),
    (0.86, 210.0, 1.2, 4.0, Color(0xFF4E7396)),
    (1.0, 190.0, 2.1, 5.2, Color(0xFF2F5560)),
    (1.14, 170.0, 1.6, 1.0, Color(0xFF1F3B3C)),
  ];
  for (final (base, height, waves, phase, color) in ridges) {
    canvas.drawPath(
      _hills(
        size,
        base: size.height * base,
        height: height,
        waves: waves,
        phase: phase,
      ),
      Paint()..color = color,
    );
  }
}

/// A lake at dusk under a moon, with pines along the near shore.
void _lake(Canvas canvas, Size size) {
  final horizon = size.height * 0.56;
  final sky = Rect.fromLTWH(0, 0, size.width, horizon);
  final water = Rect.fromLTWH(0, horizon, size.width, size.height - horizon);
  canvas.drawRect(
    sky,
    _vertical(sky, const [
      Color(0xFF141B4D),
      Color(0xFF4B3F8F),
      Color(0xFFC0648F),
      Color(0xFFF4A27A),
    ]),
  );
  final random = math.Random(3);
  for (var i = 0; i < 60; i++) {
    canvas.drawCircle(
      Offset(
        random.nextDouble() * size.width,
        random.nextDouble() * horizon * 0.55,
      ),
      0.8 + random.nextDouble() * 1.6,
      Paint()
        ..color = Colors.white.withValues(
          alpha: 0.4 + random.nextDouble() * 0.5,
        ),
    );
  }
  final moon = Offset(size.width * 0.3, size.height * 0.2);
  canvas.drawCircle(
    moon,
    120,
    Paint()
      ..shader = ui.Gradient.radial(moon, 120, const [
        Color(0x66FFF4DA),
        Color(0x00FFF4DA),
      ]),
  );
  canvas.drawCircle(moon, 30, Paint()..color = const Color(0xFFFFF4DA));
  canvas.save();
  canvas.clipRect(sky);
  canvas.drawPath(
    _hills(size, base: horizon + 30, height: 150, waves: 1.4, phase: 0.8),
    Paint()..color = const Color(0xFF3A2F6B),
  );
  canvas.drawPath(
    _hills(size, base: horizon + 50, height: 110, waves: 2.2, phase: 3.3),
    Paint()..color = const Color(0xFF251F4D),
  );
  canvas.restore();
  canvas.drawRect(
    water,
    _vertical(water, const [
      Color(0xFFB8648C),
      Color(0xFF3E3478),
      Color(0xFF12163A),
    ]),
  );
  _glitter(
    canvas,
    Offset(moon.dx, horizon),
    size.height - horizon - 60,
    const Color(0xFFFFE6D0),
  );
  // Pines, tallest at the edges so the middle of the frame stays open for the
  // play badge the bubble draws there.
  final pine = Paint()..color = const Color(0xFF0B0E24);
  canvas.drawRect(Rect.fromLTWH(0, size.height - 30, size.width, 30), pine);
  for (var i = 0; i < 26; i++) {
    final t = i / 25;
    final x = t * size.width + (random.nextDouble() - 0.5) * 24;
    final edge = (t - 0.5).abs() * 2;
    final height = 60 + edge * edge * 250 + random.nextDouble() * 40;
    final half = height * 0.2;
    final foot = size.height - 24;
    for (var tier = 0; tier < 4; tier++) {
      final top = foot - height + tier * height * 0.2;
      final spread = half * (0.45 + tier * 0.2);
      canvas.drawPath(
        Path()
          ..moveTo(x, top)
          ..lineTo(x + spread, top + height * 0.42)
          ..lineTo(x - spread, top + height * 0.42)
          ..close(),
        pine,
      );
    }
  }
}
