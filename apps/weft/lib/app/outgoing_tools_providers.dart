import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/weft_mcp.dart';
import 'package:weft_richtext/weft_richtext.dart';
import 'package:weft_store/weft_store.dart';

import '../data/chat_repository.dart';
import '../services/companion/companion_outbox.dart';
import '../services/companion/companion_tools.dart';
import '../services/companion/outgoing_tools.dart';
import '../services/schedule/scheduled_actions.dart';
import '../services/schedule/when.dart';
import 'broadcast_lists.dart';
import 'mcp_service.dart' show mcpRegistryProvider;
import 'message_scheduler.dart';
import 'outgoing_delivery.dart';
import 'outgoing_requests.dart';
import 'providers.dart';
import 'stores.dart';

/// Whether keys made before `send_message` asked in Sennit ask as well.
///
/// With false they send to one chat without asking, as they were given out
/// to, until the user picks a mode on the MCP page; everything else asks in
/// either case, and so does every new key.
const bool kExistingMcpKeysAsk = true;

/// What the user decided about the tools, and how much they ask.
final companionToolSettingsProvider = Provider<CompanionToolSettings>((ref) {
  ref.watch(settingsRevisionProvider);
  return readCompanionToolSettings(storesOrNull(ref)?.settings);
});

CompanionToolSettings readCompanionToolSettings(SettingsStore? settings) =>
    CompanionToolSettings.fromJson(settings?.getJson(kCompanionToolsKey));

/// The clock "tomorrow at nine" is read off. A seam for tests.
final wallClockProvider = Provider<WallClock>((ref) => WallClock.device);

/// The user's broadcast lists, each with the people of it who are in
/// [writable] and can be written to now. Somebody on a list twice, under two
/// networks merged since, is there once.
List<OutgoingList> outgoingLists(Ref ref, List<Chat> writable) {
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return const [];
  final all = ref.read(chatsProvider).value ?? const <Chat>[];
  final allowed = {for (final chat in writable) chat.id};
  return [
    for (final list in readBroadcastLists(settings))
      _listed(list, all, allowed),
  ];
}

OutgoingList _listed(BroadcastList list, List<Chat> all, Set<String> allowed) {
  final people = <String, OutgoingPerson>{};
  final missing = <String>{};
  for (final (i, member) in list.members.indexed) {
    final chat = resolveMember(member, all);
    final person = chat == null || !allowed.contains(chat.id)
        ? null
        : OutgoingPerson.of(chat, network: memberNetwork(member, chat));
    if (person == null) {
      missing.add(chat?.id ?? '#$i');
    } else {
      people.putIfAbsent(person.chatId, () => person);
    }
  }
  return (
    id: list.id,
    name: list.name,
    people: people.values.toList(),
    leftOut: missing.length,
  );
}

/// A [CompanionOutbox] over the app: the companion's, or the programs'.
CompanionOutbox buildOutbox(
  Ref ref, {
  required CompanionCardShelf Function() shelf,
  required WeftToolRegistry registry,
  required bool Function() enabled,
  required List<Chat> Function() chats,
}) => CompanionOutbox(
  shelf: shelf,
  registry: registry,
  enabled: enabled,
  writableChats: chats,
  scheduled: () => ref.read(messageSchedulerProvider.notifier),
  broadcast:
      ({
        required String id,
        required String listName,
        required List<OutgoingPerson> people,
        required String text,
      }) => deliverToPeople(
        ref,
        id: id,
        listName: listName,
        people: people,
        text: text,
        broadcast: true,
      ),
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

/// The tools that write to people, over [outbox].
OutgoingTools buildOutgoingTools(
  Ref ref, {
  required CompanionOutbox outbox,
  required List<Chat> Function() chats,
  required OutgoingAllowance Function(McpApiKey caller) allowance,
  Duration? window,
  bool programs = false,
  bool Function(McpApiKey caller)? sendsUnasked,
}) => OutgoingTools(
  outbox: outbox,
  settings: () => readCompanionToolSettings(storesOrNull(ref)?.settings),
  chats: chats,
  lists: () => outgoingLists(ref, chats()),
  scheduled: () => ref.read(messageSchedulerProvider.notifier),
  allowance: allowance,
  window: window,
  wallClock: ref.read(wallClockProvider),
  programs: programs,
  sendsUnasked: sendsUnasked,
);

/// The chats a program with a key may write to: all of them, as it always
/// could.
List<Chat> _programChats(Ref ref) => [
  for (final chat in ref.read(chatsProvider).value ?? const <Chat>[])
    if (chat.sources.isNotEmpty) chat,
];

/// What programs connected to the MCP server want to write, and the button
/// that lets them.
final programOutboxProvider = Provider<CompanionOutbox>(
  (ref) => buildOutbox(
    ref,
    shelf: () => ref.read(outgoingRequestsProvider.notifier),
    registry: ref.watch(mcpRegistryProvider),
    enabled: () => true,
    chats: () => _programChats(ref),
  ),
);

/// [OutgoingTools] for those programs: the same rules, limits and answers as
/// for the companion.
final programToolsProvider = Provider<OutgoingTools>((ref) {
  final allowances = <String, OutgoingAllowance>{};
  return buildOutgoingTools(
    ref,
    outbox: ref.watch(programOutboxProvider),
    chats: () => _programChats(ref),
    allowance: (caller) =>
        allowances.putIfAbsent(caller.id, OutgoingAllowance.new),
    window: kOutgoingWindow,
    programs: true,
    sendsUnasked: (caller) => !kExistingMcpKeysAsk && !caller.asks,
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
