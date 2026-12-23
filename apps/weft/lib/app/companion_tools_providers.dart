import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/weft_mcp.dart';
import 'package:weft_richtext/weft_richtext.dart';
import 'package:weft_store/weft_store.dart';

import '../data/chat_repository.dart';
import '../services/account/account_deletion.dart' show ownUserIdProvider;
import '../services/ai/auto_reply_service.dart' show AutoReplyEndpoint;
import '../services/companion/companion_outbox.dart';
import '../services/companion/companion_prompt.dart';
import '../services/companion/companion.dart';
import '../services/companion/companion_tool_desk.dart';
import '../services/companion/companion_tool_kit.dart';
import '../services/companion/companion_tool_loop.dart';
import '../services/companion/companion_tools.dart';
import '../services/companion/companion_visible_chats.dart';
import '../services/status/status_feed.dart' show statusChatIdsProvider;
import 'auto_reply_providers.dart' show autoReplyEndpointProvider;
import 'companion_providers.dart';
import 'hidden_messages.dart';
import 'labels.dart';
import 'mcp_service.dart';
import 'native_calendar_providers.dart' show calendarEventsProvider;
import 'providers.dart';
import 'session_providers.dart';
import 'snooze.dart';
import 'stores.dart';
import 'todo_providers.dart';

/// What the user decided about the companion's tools.
final companionToolSettingsProvider = Provider<CompanionToolSettings>((ref) {
  ref.watch(settingsRevisionProvider);
  return readCompanionToolSettings(storesOrNull(ref)?.settings);
});

CompanionToolSettings readCompanionToolSettings(SettingsStore? settings) =>
    CompanionToolSettings.fromJson(settings?.getJson(kCompanionToolsKey));

/// Stores what [change] makes of the settings as they are now. Called by the
/// screens, on a tap; and for a server's own list of tools, which can only
/// take permission away.
void changeCompanionTools(
  WidgetRef ref,
  CompanionToolSettings Function(CompanionToolSettings now) change,
) {
  _store(ref.read(storesProvider).settings, change);
  ref.read(settingsRevisionProvider.notifier).bump();
  // Worked out now rather than in the next build: the page underneath has its
  // providers paused, and one brought up to date while a page is being built
  // would mark that page as changed in the middle of it.
  ref.read(companionToolsActiveProvider);
}

void _store(
  SettingsStore settings,
  CompanionToolSettings Function(CompanionToolSettings now) change,
) => settings.setJson(
  kCompanionToolsKey,
  change(readCompanionToolSettings(settings)).toJson(),
);

/// Whose [kCompanionToolsKey] it is.
const String _kToolsAccountKey = 'companion.tools_account';

/// Signed in as [account]: what another account let the companion do is
/// forgotten, with its servers and their tokens. This one decides for
/// itself, over its own chats. Signing in again keeps everything.
Future<void> companionToolsSignedIn(Ref ref, String account) async {
  final stores = storesOrNull(ref);
  if (stores == null) return;
  final before = stores.settings.getString(_kToolsAccountKey);
  if (before == account) return;
  stores.settings.setString(_kToolsAccountKey, account);
  if (before == null) return;
  final servers = readCompanionToolSettings(stores.settings).servers;
  stores.settings
    ..remove(kCompanionToolsKey)
    ..remove(kCompanionToolSendsKey)
    ..remove(kCompanionToolSupportKey);
  ref.read(settingsRevisionProvider.notifier).bump();
  for (final server in servers) {
    await CompanionServerSecret.forget(stores.secrets, server.id);
  }
}

/// [companionToolsSignedIn] for whoever is signed in now.
final companionToolsAccountProvider = Provider<Future<void> Function()>(
  (ref) => () async {
    final account = ref.read(ownUserIdProvider);
    if (account != null) await companionToolsSignedIn(ref, account);
  },
);

// ---- which chats exist for the companion --------------------------------------

/// Whether any room behind [Chat] is end-to-end encrypted. A seam for tests,
/// which have no rooms to ask.
final companionChatEncryptedProvider = Provider<bool Function(Chat chat)>((
  ref,
) {
  return (chat) {
    if (chat.lastMessage?.encrypted ?? false) return true;
    if (kNoMatrix) return false;
    final session = ref.read(matrixSessionProvider);
    if (!session.isInitialized) return true;
    return chat.roomIds.any(
      (id) => session.client.getRoomById(id)?.encrypted ?? false,
    );
  };
});

/// The chats the companion's tools may know of at all: what the inbox shows,
/// less what the user left out.
///
/// Not there: requests, archived and snoozed chats, chats of a network or a
/// label hidden from the inbox, bridges' own rooms, status rooms, networks
/// kept from remote AI, chats left out here, and chats left out of the to-do
/// assistant — which is the user saying the AI does not read them.
List<Chat> companionChats(Ref ref) {
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return const [];
  final chats = ref.read(chatsProvider).value ?? const <Chat>[];
  final tools = readCompanionToolSettings(settings);
  final remote = settings.getJson(WeftSettings.remoteExcludedNetworks);
  final networks = remote?['networks'];
  return visibleToCompanion(
    chats,
    excluded: {
      ...tools.excludedChats,
      ...readTodoExcludedChats(settings),
      ...ref.read(chatRepositoryProvider).serviceChatIds,
      ...ref.read(statusChatIdsProvider),
      ...ref.read(snoozeViewProvider).active.keys,
    },
    hiddenNetworks: ref.read(hiddenFromAllProvider),
    excludedNetworks: {
      if (networks is List)
        for (final id in networks.whereType<String>()) ChatNetwork.fromId(id),
    },
    labelsOf: ref.read(chatLabelsProvider.notifier).ofChat,
    hiddenLabels: ref.read(hiddenLabelsProvider),
  );
}

/// [companionChats] whose messages may be read.
List<Chat> companionReadableChats(Ref ref) {
  final chats = companionChats(ref);
  if (ref.read(companionToolSettingsProvider).encryptedChats) return chats;
  final encrypted = ref.read(companionChatEncryptedProvider);
  return [
    for (final chat in chats)
      if (!encrypted(chat)) chat,
  ];
}

/// The to-do list and the calendar for the companion.
class _CompanionAgenda implements WeftMcpAgendaSource {
  const _CompanionAgenda(this._ref);

  final Ref _ref;

  @override
  Future<List<McpTodo>> listTodos({
    bool includeDone = false,
    int limit = 50,
  }) async {
    final readable = companionReadableChats(_ref);
    final ids = {
      for (final chat in readable) ...[chat.id, ...chat.roomIds],
    };
    return [
      for (final item in _ref.read(todoListProvider))
        // An entry made from a chat says what was said in it.
        if ((includeDone || !item.done) &&
            (item.chatId == null || ids.contains(item.chatId)) &&
            item.sources.every((s) => ids.contains(s.roomId)))
          McpTodo(
            title: item.title,
            due: item.due,
            done: item.done,
            chatTitle: item.chatTitle,
          ),
    ].take(limit).toList();
  }

  @override
  Future<List<McpEvent>> listEvents(DateTime from, DateTime to) async {
    final events = await _ref.read(
      calendarEventsProvider((
        from: DateTime(from.year, from.month, from.day),
        to: DateTime(to.year, to.month, to.day + 1),
      )).future,
    );
    return [
      for (final event in events.take(200))
        McpEvent(
          title: event.title,
          start: event.start,
          end: event.end,
          allDay: event.allDay,
          location: event.location,
        ),
    ];
  }
}

// ---- the pieces -----------------------------------------------------------------

/// The MCP server's own registry, called in-process over the companion's
/// view of the data. Nothing listens and no key exists, so it is there
/// whether or not the server is running.
final companionToolRegistryProvider = Provider<WeftToolRegistry>((ref) {
  return ref
      .watch(mcpServiceProvider)
      .registry
      .view(
        VisibleChatsDataSource(
          inner: AppMcpDataSource(ref),
          readable: () => companionReadableChats(ref),
          writable: () => companionChats(ref),
          hiddenMessages: () => ref.read(hiddenMessagesProvider),
        ),
        agenda: _CompanionAgenda(ref),
      );
});

final companionToolDeskProvider = Provider<CompanionToolDesk>((ref) {
  final desk = CompanionToolDesk();
  ref.onDispose(desk.dispose);
  return desk;
});

final companionOutboxProvider = Provider<CompanionOutbox>((ref) {
  return CompanionOutbox(
    service: () => ref.read(companionServiceProvider),
    registry: ref.watch(companionToolRegistryProvider),
    settings: () => readCompanionToolSettings(storesOrNull(ref)?.settings),
    writableChat: (id) {
      for (final chat in companionChats(ref)) {
        if (chat.id == id) return chat;
      }
      return null;
    },
    unsend:
        ({
          required String chatId,
          required String roomId,
          required String text,
          required DateTime at,
        }) => _unsend(
          ref.read(chatRepositoryProvider),
          chatId: chatId,
          roomId: roomId,
          text: text,
          at: at,
        ),
    store: storesOrNull(ref)?.settings,
  );
});

/// Finds the user's own message that says [text], sent around [at], and
/// deletes it for everyone.
Future<bool> _unsend(
  ChatRepository repository, {
  required String chatId,
  required String roomId,
  required String text,
  required DateTime at,
}) async {
  String plain(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();
  final wanted = plain(text);
  final timeline = await repository.timelineFor(chatId);
  var view = timeline.view();
  if (view.messages.isEmpty && timeline.hasMoreHistory) {
    view = await timeline.loadMoreUntilVisibleGrowth();
  }
  WeftMessage? best;
  Duration away(WeftMessage m) => m.timestamp.difference(at).abs();
  for (final message in view.messages) {
    if (!message.isOwn || message.redacted || message.roomId != roomId) {
      continue;
    }
    if (away(message) > const Duration(minutes: 5)) continue;
    if (plain(message.body) != wanted &&
        plain(plainTextOf(message)) != wanted) {
      continue;
    }
    if (best == null || away(message) < away(best)) best = message;
  }
  if (best == null) return false;
  await repository.redact(chatId, best.eventId);
  return true;
}

// ---- the user's servers -----------------------------------------------------------

/// A server's address and token, as the keychain holds them.
@immutable
class CompanionServerSecret {
  const CompanionServerSecret({required this.url, this.token = ''});

  final String url;
  final String token;

  static String keyFor(String id) => 'companion_mcp_$id';

  static Future<CompanionServerSecret?> read(
    SecretStore secrets,
    String id,
  ) async {
    final text = await secrets.read(keyFor(id));
    if (text == null) return null;
    try {
      final json = jsonDecode(text);
      if (json is! Map || json['url'] is! String) return null;
      return CompanionServerSecret(
        url: json['url'] as String,
        token: json['token'] as String? ?? '',
      );
    } on FormatException {
      return null;
    }
  }

  Future<void> write(SecretStore secrets, String id) =>
      secrets.write(keyFor(id), jsonEncode({'url': url, 'token': token}));

  static Future<void> forget(SecretStore secrets, String id) =>
      secrets.delete(keyFor(id));

  McpHttpClient? open(http.Client? client) => checkMcpServerUrl(url) != null
      ? null
      : McpHttpClient(
          url: Uri.parse(url.trim()),
          token: token.trim(),
          httpClient: client,
        );
}

/// The HTTP client servers are asked with; null for one of its own. A seam
/// for tests, which answer for the server.
final companionServerHttpProvider = Provider<http.Client?>((ref) => null);

// ---- whether the model can use tools ------------------------------------------------

/// What is known about the chosen model and tools.
enum CompanionToolSupport {
  unknown,
  works,

  /// The model or its server refused them, or ignored them.
  unsupported,

  /// The model on this device: Sennit gives it none.
  onDevice,
}

String? _supportKey(AutoReplyEndpoint? endpoint) => endpoint == null
    ? null
    : LlmModelSettings.keyFor(endpoint.baseUrl, endpoint.model);

final companionToolSupportProvider = Provider<CompanionToolSupport>((ref) {
  ref.watch(settingsRevisionProvider);
  final endpoint = ref.watch(autoReplyEndpointProvider);
  if (endpoint == null) return CompanionToolSupport.unknown;
  if (isOnDeviceLlm(endpoint.baseUrl)) return CompanionToolSupport.onDevice;
  final stored = storesOrNull(ref)?.settings.getJson(kCompanionToolSupportKey);
  if (stored?['model'] != _supportKey(endpoint)) {
    return CompanionToolSupport.unknown;
  }
  return stored?['works'] == true
      ? CompanionToolSupport.works
      : CompanionToolSupport.unsupported;
});

void _noteSupport(Ref ref, AutoReplyEndpoint endpoint, {required bool works}) {
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return;
  final next = {'model': _supportKey(endpoint), 'works': works};
  if (mapEquals(settings.getJson(kCompanionToolSupportKey), next)) return;
  settings.setJson(kCompanionToolSupportKey, next);
  ref.read(settingsRevisionProvider.notifier).bump();
}

/// Whether the model is being asked whether it can use tools.
class CompanionToolCheck extends Notifier<bool> {
  @override
  bool build() => false;

  /// Asks the chosen model to use a harmless tool and remembers whether it
  /// did. False when it did not answer.
  Future<bool> run() async {
    final endpoint = ref.read(autoReplyEndpointProvider);
    if (state || endpoint == null || isOnDeviceLlm(endpoint.baseUrl)) {
      return false;
    }
    state = true;
    try {
      final works = await probeToolSupport(
        baseUrl: endpoint.baseUrl,
        model: endpoint.model,
        apiKey: endpoint.apiKey,
        budget: endpoint.budget,
        client: ref.read(companionAiClientProvider),
      );
      if (!ref.mounted || works == null) return false;
      _noteSupport(ref, endpoint, works: works);
      return true;
    } finally {
      if (ref.mounted) state = false;
    }
  }
}

final companionToolCheckProvider = NotifierProvider<CompanionToolCheck, bool>(
  CompanionToolCheck.new,
);

/// Whether the companion has tools it can use: something is switched on, and
/// the model is not known to be unable.
final companionToolsActiveProvider = Provider<bool>(
  (ref) =>
      !kRemoteClient &&
      ref.watch(companionToolSettingsProvider).any &&
      switch (ref.watch(companionToolSupportProvider)) {
        CompanionToolSupport.unknown || CompanionToolSupport.works => true,
        CompanionToolSupport.unsupported ||
        CompanionToolSupport.onDevice => false,
      },
);

// ---- an answer ------------------------------------------------------------------------

/// Writes the companion's answer with its tools, or null when it has none
/// to use. Only ever for an answer to the user: a message the companion
/// starts itself never gets here.
Future<CompanionResult>? answerWithTools(
  Ref ref, {
  required AutoReplyEndpoint endpoint,
  required String system,
  required List<CompanionMessage> conversation,
  required bool systemHoldsSennitData,
}) {
  if (!ref.read(companionToolsActiveProvider)) return null;
  return _answerWithTools(
    ref,
    endpoint: endpoint,
    system: system,
    conversation: conversation,
    systemHoldsSennitData: systemHoldsSennitData,
  );
}

Future<CompanionResult> _answerWithTools(
  Ref ref, {
  required AutoReplyEndpoint endpoint,
  required String system,
  required List<CompanionMessage> conversation,
  required bool systemHoldsSennitData,
}) async {
  final stores = ref.read(storesProvider);
  final desk = ref.read(companionToolDeskProvider);
  final stopped = desk.start();
  // Held for the whole answer: the inbox may not be there to do it.
  final chats = ref.listen(chatsProvider, (_, _) {});
  final kit = CompanionToolKit(
    registry: ref.read(companionToolRegistryProvider),
    settings: () => readCompanionToolSettings(stores.settings),
    // Merged into what is stored now, tool by tool, and never bringing back
    // a server or a permission the user took away meanwhile.
    saveServer: (server) {
      if (readCompanionToolSettings(stores.settings).server(server.id) ==
          null) {
        return;
      }
      _store(stores.settings, (now) => now.withServer(server));
      ref.read(settingsRevisionProvider.notifier).bump();
    },
    desk: desk,
    outbox: ref.read(companionOutboxProvider),
    writableChats: () => companionChats(ref),
    openServer: (server) async => (await CompanionServerSecret.read(
      stores.secrets,
      server.id,
    ))?.open(ref.read(companionServerHttpProvider)),
    enabled: () => companionOnNow(ref),
    stopped: stopped,
  );
  try {
    if (chats.read().value == null) {
      await Future.any<void>([
        ref
            .read(chatsProvider.future)
            .then<void>((_) {}, onError: (Object _) {}),
        stopped.future,
      ]).timeout(const Duration(seconds: 10), onTimeout: () {});
    }
    await kit.open();
    return await askCompanionWithTools(
      baseUrl: endpoint.baseUrl,
      model: endpoint.model,
      apiKey: endpoint.apiKey,
      system: system,
      conversation: conversation,
      systemHoldsSennitData: systemHoldsSennitData,
      kit: kit,
      onSupport: ({required usesTools}) =>
          _noteSupport(ref, endpoint, works: usesTools),
      budget: endpoint.budget,
      client: ref.read(companionAiClientProvider),
    );
  } finally {
    chats.close();
    kit.close();
    desk.finish(stopped);
  }
}
