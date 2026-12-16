import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/providers.dart';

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
/// search matches the name, the number however it was typed, and the network
/// (see [chatMatchesQuery]).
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
    final shown = [
      for (final chat in ordered)
        if (chatMatchesQuery(chat, _query)) chat,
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
                        final hint = chatNetworkHint(l10n, chat);
                        return CheckboxListTile(
                          value: _picked.contains(widget.keyOf(chat)),
                          onChanged: (on) => _toggle(chat, on: on ?? false),
                          secondary: WeftAvatar(
                            label: chat.title,
                            imageUrl: chat.avatarUrl,
                            imageHeaders: headers,
                            networks: chat.networks,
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
                          subtitle: hint == null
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

/// The networks and bridges a chat comes in on, as a reader would say them:
/// "WhatsApp", "WhatsApp and Signal". Null for a chat with none known.
String? chatNetworkHint(AppL10n l10n, Chat chat) {
  final names = [for (final network in chat.inboxNetworks) network.label];
  return switch (names.length) {
    0 => null,
    1 => names.single,
    2 => l10n.networkNamesTwo(names.first, names.last),
    _ => l10n.networkNamesMany(
      names.sublist(0, names.length - 1).join(l10n.listSeparator),
      names.last,
    ),
  };
}

/// Whether [chat] is one the user typing [query] is looking for.
///
/// Every word of the query has to turn up in the chat's name, a handle behind
/// it, or the name of a network it comes in on — in any case and with or
/// without accents, so "jose" finds "José" and "whatsapp anna" finds Anna on
/// WhatsApp. A query that is a phone number is compared by its digits alone,
/// so "+44 7984" finds "+447984917261" and the other way round.
bool chatMatchesQuery(Chat chat, String query) {
  final wanted = foldForSearch(query);
  if (wanted.isEmpty) return true;
  final haystack = [
    chat.title,
    for (final source in chat.sources) ?source.handleId,
    for (final network in chat.inboxNetworks) network.label,
  ];

  if (_phoneLike.hasMatch(query)) {
    final digits = query.replaceAll(_nonDigit, '');
    if (digits.length >= 3 &&
        haystack.any((s) => s.replaceAll(_nonDigit, '').contains(digits))) {
      return true;
    }
  }

  final folded = haystack.map(foldForSearch).join('\n');
  return wanted.split(' ').every(folded.contains);
}

/// Lower case, accents taken off, runs of whitespace made one space.
String foldForSearch(String value) {
  final lower = value.trim().toLowerCase();
  final out = StringBuffer();
  for (final rune in lower.runes) {
    final char = String.fromCharCode(rune);
    out.write(_unaccented[char] ?? char);
  }
  return out.toString().replaceAll(_whitespace, ' ');
}

/// Digits and the characters people write numbers with, and at least one
/// digit.
final RegExp _phoneLike = RegExp(r'^[\s\d+()\-./]*\d[\s\d+()\-./]*$');
final RegExp _nonDigit = RegExp(r'\D');
final RegExp _whitespace = RegExp(r'\s+');

/// Lower-case Latin letters with a mark, and what they read as without it.
const Map<String, String> _unaccented = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', //
  'ă': 'a', 'ą': 'a', 'æ': 'ae', 'ç': 'c', 'ć': 'c', 'č': 'c', 'ĉ': 'c', //
  'ď': 'd', 'đ': 'd', 'ð': 'd', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', //
  'ē': 'e', 'ė': 'e', 'ę': 'e', 'ě': 'e', 'ğ': 'g', 'ģ': 'g', 'ì': 'i', //
  'í': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'į': 'i', 'ı': 'i', 'ķ': 'k', //
  'ł': 'l', 'ļ': 'l', 'ľ': 'l', 'ĺ': 'l', 'ñ': 'n', 'ń': 'n', 'ň': 'n', //
  'ņ': 'n', 'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', //
  'ō': 'o', 'ő': 'o', 'œ': 'oe', 'ŕ': 'r', 'ř': 'r', 'ś': 's', 'š': 's', //
  'ş': 's', 'ș': 's', 'ß': 'ss', 'ť': 't', 'ţ': 't', 'ț': 't', 'þ': 'th', //
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ů': 'u', 'ű': 'u', //
  'ų': 'u', 'ý': 'y', 'ÿ': 'y', 'ź': 'z', 'ż': 'z', 'ž': 'z', //
};
