import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:weft/app/broadcast_lists.dart';
import 'package:weft/app/companion_providers.dart';
import 'package:weft/app/companion_tools_providers.dart';
import 'package:weft/app/mcp_service.dart';
import 'package:weft/app/message_scheduler.dart';
import 'package:weft/app/outgoing_notices.dart';
import 'package:weft/app/outgoing_requests.dart';
import 'package:weft/app/outgoing_tools_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft/services/companion/companion_service.dart';
import 'package:weft/services/companion/companion_tool_desk.dart';
import 'package:weft/services/companion/companion_tools.dart';
import 'package:weft/services/schedule/scheduled_actions.dart';
import 'package:weft/services/schedule/when.dart';
import 'package:weft_ai/testing.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/testing.dart';
import 'package:weft_mcp/weft_mcp.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import 'companion_fixtures.dart' show SilentNotices;
import 'recording_repository.dart';
import 'silent_outgoing_notices.dart';

/// Invented people for the companion's tools to read and write to.
class ToolsRepository extends RecordingChatRepository {
  ToolsRepository(this.chats, {this.messages = const []})
    : super(DemoChatRepository());

  final List<Chat> chats;
  final List<WeftMessage> messages;
  Set<String> services = {};

  /// Makes sending fail.
  bool sendFails = false;

  /// Makes sending to these chats fail.
  Set<String> refuses = {};

  /// Makes the server keep every mute as it is.
  bool keepsMutes = false;

  @override
  Future<void> setMuted(String chatId, {required bool muted}) => keepsMutes
      ? Future.error(StateError('refused'))
      : super.setMuted(chatId, muted: muted);

  /// Holds back every send until it completes.
  Completer<void>? hold;

  /// What went out: to which chat, on which network, saying what.
  final List<({String chat, String? network, String body})> sent = [];

  @override
  Set<String> get serviceChatIds => services;

  @override
  Stream<List<Chat>> watchChats() => Stream.value(chats);

  @override
  Chat? chatForRoom(String roomId) =>
      chats.where((c) => c.roomIds.contains(roomId)).firstOrNull;

  @override
  Future<MergedTimeline> timelineFor(String chatId) async {
    final chat = chats.firstWhere((c) => c.id == chatId);
    return MergedTimeline(
      sources: [
        for (final source in chat.sources)
          InMemoryTimelineSource(
            roomId: source.roomId,
            network: source.network,
            pageSize: 200,
            history: [
              for (final m in messages)
                if (m.roomId == source.roomId) m,
            ],
          ),
      ],
    );
  }

  @override
  Future<void> send(String chatId, String body, {ChatNetwork? via}) async {
    await hold?.future;
    if (sendFails || refuses.contains(chatId)) throw StateError('refused');
    sent.add((chat: chatId, network: via?.id, body: body));
  }

  @override
  Future<void> redact(String chatId, String eventId) async =>
      calls.add(RecordedCall('redact', eventId: eventId));
}

final DateTime toolsNow = DateTime.utc(2026, 12, 18, 17, 5);

WeftMessage toolsMessage(
  String room,
  String text, {
  String? id,
  bool own = false,
  String sender = 'Anna Berg',
  ChatNetwork network = ChatNetwork.whatsapp,
  DateTime? at,
}) => WeftMessage(
  eventId: id ?? '\$${text.hashCode}',
  roomId: room,
  network: network,
  senderId: own ? '@me:example.org' : '@anna:example.org',
  senderName: own ? 'Me' : sender,
  timestamp: at ?? toolsNow,
  kind: MessageKind.text,
  isOwn: own,
  body: text,
);

Chat toolsChat(
  String id,
  String title, {
  ChatNetwork network = ChatNetwork.whatsapp,
  String? handle,
  bool archived = false,
  WeftMessage? last,
}) => Chat(
  id: id,
  title: title,
  archived: archived,
  lastMessage: last,
  sources: [ChatSource(roomId: id, network: network, handleId: handle)],
);

LlmToolCall toolCall(String name, [String arguments = '{}']) => LlmToolCall(
  id: 'c-$name-${arguments.hashCode}',
  name: name,
  arguments: arguments,
);

/// A keychain in memory, in place of the platform's.
Map<String, String> fakeKeychain() {
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final values = <String, String>{};
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    final args = (call.arguments as Map).cast<String, Object?>();
    final key = args['key'] as String?;
    switch (call.method) {
      case 'read':
        return values[key];
      case 'write':
        values[key!] = args['value']! as String;
      case 'delete':
        values.remove(key);
      case 'containsKey':
        return values.containsKey(key);
      case 'readAll':
        return values;
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return values;
}

/// Settings with the companion on and a model of the user's own.
WeftStores toolsStores(CompanionToolSettings tools) {
  fakeKeychain();
  final stores = WeftStores.inMemory();
  addTearDown(stores.dispose);
  stores.settings
    ..setString(WeftSettings.llmBaseUrl, 'http://localhost:11434/v1')
    ..setString(WeftSettings.llmModel, 'qwen3:8b')
    ..setBool(kCompanionEnabledKey, value: true)
    ..setJson(kCompanionToolsKey, tools.toJson());
  return stores;
}

/// The companion with its real tools, over invented chats, a scripted model
/// and a server in memory. The MCP server of Sennit itself never runs. With
/// [stores] of an earlier one it is the app started again, `tools` included.
class ToolsWorld {
  ToolsWorld({
    List<Chat>? chats,
    List<WeftMessage> messages = const [],
    CompanionToolSettings tools = const CompanionToolSettings(),
    this.encrypted = const {},
    FakeMcpServer? server,
    WeftStores? stores,
  }) : repository = ToolsRepository(
         chats ??
             [
               toolsChat('!anna', 'Anna Berg'),
               toolsChat('!ben', 'Ben Holt', network: ChatNetwork.signal),
             ],
         messages: messages,
       ),
       server = server ?? FakeMcpServer(),
       stores = stores ?? toolsStores(tools) {
    ai = FakeLlmClient(
      respond: (request) {
        // The list goes on growing after it was sent.
        _told.add('${request.body['messages']}');
        final step = script.isEmpty
            ? const FakeLlmReply.text('Done.')
            : script.removeAt(0);
        return step;
      },
    );
    container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(this.stores),
        storesBootstrapProvider.overrideWith((ref) async => this.stores),
        chatRepositoryProvider.overrideWithValue(repository),
        companionAiClientProvider.overrideWithValue(ai),
        companionNoticesProvider.overrideWithValue(SilentNotices()),
        outgoingNoticesProvider.overrideWithValue(notices),
        broadcastPauseProvider.overrideWithValue((_) async {}),
        wallClockProvider.overrideWithValue(WallClock.named('Europe/Berlin')!),
        companionServerHttpProvider.overrideWithValue(
          this.server as http.Client,
        ),
        companionChatEncryptedProvider.overrideWithValue(
          (chat) => encrypted.contains(chat.id),
        ),
      ],
    );
    addTearDown(container.dispose);
  }

  final ToolsRepository repository;
  final SilentOutgoingNotices notices = SilentOutgoingNotices();
  final FakeMcpServer server;
  final WeftStores stores;
  final Set<String> encrypted;
  late final FakeLlmClient ai;
  late final ProviderContainer container;

  /// What the model answers, one per request; "Done." once it is empty.
  final List<FakeLlmReply> script = [];

  CompanionService get service => container.read(companionServiceProvider);
  CompanionToolDesk get desk => container.read(companionToolDeskProvider);
  CompanionToolSettings get tools => readCompanionToolSettings(stores.settings);

  void setTools(CompanionToolSettings Function(CompanionToolSettings) change) {
    stores.settings.setJson(kCompanionToolsKey, change(tools).toJson());
    container.read(settingsRevisionProvider.notifier).bump();
  }

  /// Loads the inbox; call before [say].
  Future<void> ready() async {
    container.listen(chatsProvider, (_, _) {});
    await container.read(chatsProvider.future);
  }

  /// Adds a server and what the user decided about its tools.
  Future<CompanionToolServer> addServer({
    String id = 's1',
    bool on = true,
    bool allowed = false,
    String url = 'https://mcp.example.com/mcp',
    String token = '',
  }) async {
    await CompanionServerSecret(
      url: url,
      token: token,
    ).write(stores.secrets, id);
    final entry = CompanionToolServer(
      id: id,
      name: 'Home',
      host: 'x',
    ).listing([for (final tool in server.tools) ?McpRemoteTool.fromJson(tool)]);
    final decided = entry.copyWith(
      tools: [
        for (final t in entry.tools) t.copyWith(on: on, allowed: allowed),
      ],
    );
    setTools((s) => s.withServer(decided));
    return decided;
  }

  /// The user writes [text]; returns once the answer is there.
  Future<void> say(String text) async {
    await service.send(text);
  }

  /// The cards in the conversation, oldest first.
  List<CompanionMessage> get cards => [
    for (final m in service.snapshot.conversation)
      if (m.card != null) m,
  ];

  /// Everything the model was told in request [i].
  String told(int i) => _told[i];
  final List<String> _told = [];

  /// The names of the tools offered in request [i].
  List<String> offered(int i) => [
    for (final tool in ai.requests[i].body['tools'] as List? ?? const [])
      ((tool as Map)['function'] as Map)['name'] as String,
  ];

  /// A broadcast list of the chats with these ids.
  void saveList(String id, String name, List<String> chatIds) => container
      .read(broadcastListStoreProvider)
      .save(
        BroadcastList(
          id: id,
          name: name,
          members: [
            for (final chat in repository.chats)
              if (chatIds.contains(chat.id)) BroadcastMember.ofChat(chat),
          ],
          updatedAt: toolsNow,
        ),
      );

  MessageScheduler get scheduler =>
      container.read(messageSchedulerProvider.notifier);
  List<ScheduledMessage> get scheduled =>
      container.read(messageSchedulerProvider);

  /// What programs asked for.
  List<OutgoingRequest> get requests =>
      container.read(outgoingRequestsProvider);

  /// A key as the MCP page makes it. The tools are called the way the server
  /// calls them, without a port being opened.
  McpApiKey programKey({
    String label = 'Desk',
    Set<McpScope> scopes = const {McpScope.read, McpScope.send},
  }) => container
      .read(mcpServiceProvider)
      .createKey(label: label, scopes: scopes)
      .record;

  Future<ToolCallOutcome> callAs(
    McpApiKey key,
    String tool, [
    Map<String, Object?> args = const {},
  ]) => container.read(mcpServiceProvider).registry.call(tool, args, key: key);
}
