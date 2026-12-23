import 'package:weft_domain/weft_domain.dart';
import 'package:weft_mcp/weft_mcp.dart';

/// The chats out of [chats] the companion's tools may know of.
///
/// The inbox's own rule, without the filters picked for looking around in
/// it: a chat the inbox keeps out of sight is one the companion does not
/// have. A merged chat is out as soon as one of its networks is in
/// [excludedNetworks]: its messages cannot be told apart by who may read
/// them.
List<Chat> visibleToCompanion(
  Iterable<Chat> chats, {
  required Set<String> excluded,
  required Set<ChatNetwork> hiddenNetworks,
  required Set<ChatNetwork> excludedNetworks,
  required Set<String> Function(String chatId) labelsOf,
  required Set<String> hiddenLabels,
}) => [
  for (final chat in chats)
    if (!chat.archived &&
        !chat.isPendingRequest &&
        chat.sources.isNotEmpty &&
        !excluded.contains(chat.id) &&
        // Kept by room from before a merge.
        !chat.roomIds.any(excluded.contains) &&
        !chat.networks.any(excludedNetworks.contains) &&
        !chat.networks.every(hiddenNetworks.contains) &&
        !_allHidden(labelsOf(chat.id), hiddenLabels))
      chat,
];

bool _allHidden(Set<String> labels, Set<String> hidden) =>
    labels.isNotEmpty && hidden.isNotEmpty && labels.every(hidden.contains);

/// [inner] with every chat but the visible ones missing: not refused, not
/// counted, simply not there.
class VisibleChatsDataSource implements WeftMcpDataSource {
  VisibleChatsDataSource({
    required WeftMcpDataSource inner,
    required List<Chat> Function() readable,
    required List<Chat> Function() writable,
    required Set<String> Function() hiddenMessages,
  }) : _inner = inner,
       _readable = readable,
       _writable = writable,
       _hiddenMessages = hiddenMessages;

  final WeftMcpDataSource _inner;

  /// The chats that may be read, and those that may be written to.
  final List<Chat> Function() _readable;
  final List<Chat> Function() _writable;

  /// Event ids the user hid for themselves.
  final Set<String> Function() _hiddenMessages;

  static const int _all = 1 << 30;

  /// The ids that may be read: of the chats, and of the rooms behind them.
  Set<String> _ids() => {
    for (final chat in _readable()) ...[chat.id, ...chat.roomIds],
  };

  @override
  Future<List<McpChatSummary>> listChats({
    int limit = 50,
    String? network,
  }) async {
    final chats = {for (final chat in _readable()) chat.id: chat};
    final hidden = _hiddenMessages();
    final listed = await _inner.listChats(limit: _all, network: network);
    return [
      for (final chat in listed)
        if (chats[chat.id] case final known?)
          if (hidden.contains(known.lastMessage?.eventId))
            McpChatSummary(
              id: chat.id,
              title: chat.title,
              networks: chat.networks,
              unreadCount: chat.unreadCount,
              lastMessageAt: chat.lastMessageAt,
              isMerged: chat.isMerged,
            )
          else
            chat,
    ].take(limit).toList();
  }

  @override
  Future<List<McpMessage>> getChat(String chatId, {int limit = 50}) async {
    if (!_ids().contains(chatId)) {
      throw ArgumentError('There is no chat with this id');
    }
    final hidden = _hiddenMessages();
    return [
      for (final message in await _inner.getChat(chatId, limit: limit))
        if (!hidden.contains(message.eventId)) message,
    ];
  }

  @override
  Future<List<McpMessage>> searchMessages(
    String query, {
    int limit = 20,
    String? network,
    String? chatId,
    DateTime? after,
    DateTime? before,
  }) async {
    final ids = _ids();
    if (ids.isEmpty || (chatId != null && !ids.contains(chatId))) {
      return const [];
    }
    final hidden = _hiddenMessages();
    final found = await _inner.searchMessages(
      query,
      // Room for the ones that are then left out.
      limit: chatId == null ? limit * 5 : limit,
      network: network,
      chatId: chatId,
      after: after,
      before: before,
    );
    return [
      for (final message in found)
        if (ids.contains(message.chatId) && !hidden.contains(message.eventId))
          message,
    ].take(limit).toList();
  }

  @override
  Future<List<McpContact>> listContacts({int limit = 100}) async {
    final ids = _ids();
    final contacts = <McpContact>[];
    for (final contact in await _inner.listContacts(limit: _all)) {
      final handles = [
        for (final handle in contact.handles)
          if (ids.contains(handle.chatId)) handle,
      ];
      if (handles.isEmpty) continue;
      contacts.add(
        McpContact(
          id: contact.id,
          displayName: contact.displayName,
          handles: handles,
        ),
      );
      if (contacts.length >= limit) break;
    }
    return contacts;
  }

  @override
  Future<String> sendMessage(String chatId, String body, {String? network}) {
    if (!_writable().any((chat) => chat.id == chatId)) {
      throw ArgumentError('There is no chat with this id');
    }
    return _inner.sendMessage(chatId, body, network: network);
  }

  @override
  Future<List<McpBridgeStatus>> bridgeStatus() => _inner.bridgeStatus();

  @override
  Future<void> markRead(String chatId) => _notHere();

  @override
  Future<void> mergeContacts(String handleIdA, String handleIdB) => _notHere();

  /// Not the companion's to do, and its scopes do not reach here.
  static Future<Never> _notHere() async =>
      throw UnsupportedError('Not available to the companion');
}
