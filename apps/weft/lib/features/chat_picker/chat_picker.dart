import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/chat_search.dart';
import '../../app/localisation.dart';
import '../../app/phone_search.dart';
import '../../app/providers.dart';

export '../../app/chat_search.dart';

/// Opens [ChatPicker] as a page of its own and returns the chats ticked when
/// the user tapped Done, or null when they went back without choosing.
///
/// A full page rather than a dialog: the list is every conversation the user
/// has, and on a phone a dialog of a few hundred phone numbers with no search
/// is a list nobody finds anything in.
Future<List<Chat>?> pushChatPicker(
  BuildContext context, {
  required String title,
  Set<String> initial = const {},
  String Function(Chat chat) keyOf = chatPickerIdOf,
  bool Function(Chat chat)? include,
  Comparator<Chat>? order,
}) => Navigator.of(context).push(
  MaterialPageRoute<List<Chat>>(
    builder: (_) => ChatPicker(
      title: title,
      initial: initial,
      keyOf: keyOf,
      include: include,
      order: order,
    ),
  ),
);

/// The key a picker ticks a chat by when the caller names none: its id.
String chatPickerIdOf(Chat chat) => chat.id;

/// Every conversation, searchable, with several to tick at once.
///
/// What was ticked when the picker opened comes first, then the rest in
/// [order] — most recent activity first unless the caller says otherwise. The
/// search matches the name and the network (see [chatMatchesQuery]) and the
/// number however it was typed (see [phoneMatchesProvider]).
class ChatPicker extends ConsumerStatefulWidget {
  const ChatPicker({
    super.key,
    required this.title,
    this.initial = const {},
    this.keyOf = chatPickerIdOf,
    this.include,
    this.order,
  });

  final String title;

  /// Keys, as [keyOf] makes them, of the chats ticked to begin with.
  final Set<String> initial;

  /// What a chat is ticked by: its id, or for a rule about a person the
  /// contact it belongs to.
  final String Function(Chat chat) keyOf;

  /// Which chats are offered. By default every chat that is not archived and
  /// still has a room behind it, and any chat already ticked.
  final bool Function(Chat chat)? include;

  final Comparator<Chat>? order;

  @override
  ConsumerState<ChatPicker> createState() => _ChatPickerState();
}

class _ChatPickerState extends ConsumerState<ChatPicker> {
  late final Set<String> _picked = {...widget.initial};
  final TextEditingController _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _offered(Chat chat) =>
      widget.include?.call(chat) ??
      ((!chat.archived && chat.sources.isNotEmpty) ||
          widget.initial.contains(widget.keyOf(chat)));

  void _toggle(Chat chat, {required bool on}) => setState(() {
    final key = widget.keyOf(chat);
    if (on) {
      _picked.add(key);
    } else {
      _picked.remove(key);
    }
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final all = ref.watch(chatsProvider).value ?? const <Chat>[];
    final seen = <String>{};
    final offered = [
      for (final chat in all)
        // A person spanning two legs that were never merged would otherwise
        // be listed twice under the one key.
        if (_offered(chat) && seen.add(widget.keyOf(chat))) chat,
    ]..sort(widget.order ?? Chat.byActivity);
    final ordered = [
      for (final chat in offered)
        if (widget.initial.contains(widget.keyOf(chat))) chat,
      for (final chat in offered)
        if (!widget.initial.contains(widget.keyOf(chat))) chat,
    ];
    final phones = ref.watch(phoneMatchesProvider(_query));
    final shown = [
      for (final chat in ordered)
        if (chatMatchesQuery(chat, _query) || phones.containsKey(chat.id)) chat,
    ];
    final headers = ref.watch(mediaHeadersProvider);

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(widget.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop([
              for (final chat in ordered)
                if (_picked.contains(widget.keyOf(chat))) chat,
            ]),
            child: Text(l10n.commonDone),
          ),
        ],
      ),
      body: WeftReadingPane(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(WeftSpace.lg),
              child: TextField(
                controller: _search,
                inputFormatters: const [TabMovesFocusFormatter()],
                onChanged: (value) => setState(() => _query = value),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: l10n.shareSearchChats,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: l10n.shareClearSearch,
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () {
                            _search.clear();
                            setState(() => _query = '');
                          },
                        ),
                  border: const OutlineInputBorder(
                    borderRadius: WeftRadius.pill,
                  ),
                ),
              ),
            ),
            Expanded(
              child: shown.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(WeftSpace.xl),
                      child: Text(
                        ordered.isEmpty
                            ? l10n.chatPickerEmpty
                            : l10n.settingsChatsNoMatch,
                        textAlign: TextAlign.center,
                        style: context.text.bodyMedium?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, i) {
                        final chat = shown[i];
                        final hint = [
                          ?phoneMatchNote(l10n, phones[chat.id], chat.title),
                          ?chatNetworkHint(l10n, chat),
                        ].join(' · ');
                        return CheckboxListTile(
                          value: _picked.contains(widget.keyOf(chat)),
                          onChanged: (on) => _toggle(chat, on: on ?? false),
                          secondary: WeftAvatar(
                            label: chat.title,
                            imageUrl: chat.avatarUrl,
                            imageHeaders: headers,
                            networks: chat.networks,
                            bridge: chat.soleBridge,
                            size: 40,
                          ),
                          title: Text(
                            chat.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          // Two chats with the same number are usually the same
                          // person on two networks; this is what tells them
                          // apart.
                          subtitle: hint.isEmpty
                              ? null
                              : Text(
                                  hint,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
