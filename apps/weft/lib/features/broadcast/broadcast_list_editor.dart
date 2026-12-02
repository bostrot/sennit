import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/broadcast_lists.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../chat/send_network_chip.dart';
import 'broadcast_lists_screen.dart' show BroadcastListBadge;

/// The colours a list can wear, besides the theme's own.
const List<int> kBroadcastListColours = [
  0xFFE57373,
  0xFFFFB74D,
  0xFFFFF176,
  0xFF81C784,
  0xFF4FC3F7,
  0xFF9575CD,
  0xFFF06292,
];

/// Makes a list, or changes [list]: its name, emoji, colour and people.
///
/// [members] seeds a new list — "Save as list" after ticking chats. Returns
/// the list as saved, or null when the user left without saving or deleted
/// it.
Future<BroadcastList?> showBroadcastListEditor(
  BuildContext context, {
  BroadcastList? list,
  List<BroadcastMember> members = const [],
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<BroadcastList>(
      builder: (_) => BroadcastListEditor(list: list, members: members),
    ),
  );
}

class BroadcastListEditor extends ConsumerStatefulWidget {
  const BroadcastListEditor({super.key, this.list, this.members = const []});

  final BroadcastList? list;
  final List<BroadcastMember> members;

  @override
  ConsumerState<BroadcastListEditor> createState() =>
      _BroadcastListEditorState();
}

class _BroadcastListEditorState extends ConsumerState<BroadcastListEditor> {
  late final TextEditingController _name = TextEditingController(
    text: widget.list?.name ?? '',
  );
  late final TextEditingController _emoji = TextEditingController(
    text: widget.list?.emoji ?? '',
  );
  late int? _colour = widget.list?.color;
  late List<BroadcastMember> _members = [
    ...?widget.list?.members,
    ...widget.members,
  ];

  @override
  void dispose() {
    _name.dispose();
    _emoji.dispose();
    super.dispose();
  }

  BroadcastList get _draft => BroadcastList(
    id: widget.list?.id ?? BroadcastListStore.newId(),
    name: _name.text.trim(),
    emoji: _emoji.text.trim().characters.firstOrNull,
    color: _colour,
    members: _members,
    updatedAt: clock.now(),
  );

  void _save() {
    final list = _draft;
    ref.read(broadcastListStoreProvider).save(list);
    Navigator.of(context).pop(list);
  }

  Future<void> _delete() async {
    final list = widget.list;
    if (list == null) return;
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.broadcastListDelete),
        content: Text(l10n.broadcastListDeleteConfirm(list.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.commonDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    ref.read(broadcastListStoreProvider).delete(list.id);
    Navigator.of(context).pop();
  }

  Future<void> _addPeople(List<Chat> chats) async {
    final already = {
      for (final member in _members) ?resolveMember(member, chats)?.id,
    };
    final picked = await Navigator.of(context).push(
      MaterialPageRoute<List<Chat>>(
        builder: (_) => _PeoplePicker(initial: already),
      ),
    );
    if (picked == null || !mounted) return;
    final pickedIds = {for (final chat in picked) chat.id};
    // Kept as they were, network pick and all, unless unticked; a person
    // whose chat is not on this device is not in the picker to untick.
    bool keep(BroadcastMember member) {
      final id = resolveMember(member, chats)?.id;
      return id == null || pickedIds.contains(id);
    }

    setState(() {
      _members = [
        ..._members.where(keep),
        for (final chat in picked)
          if (!already.contains(chat.id)) BroadcastMember.ofChat(chat),
      ];
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final canSave = _name.text.trim().isNotEmpty;

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(
          widget.list == null ? l10n.broadcastListNew : l10n.broadcastListEdit,
        ),
        actions: [
          if (widget.list != null)
            IconButton(
              tooltip: l10n.broadcastListDelete,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: _delete,
            ),
          TextButton(
            onPressed: canSave ? _save : null,
            child: Text(l10n.commonSave),
          ),
        ],
      ),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BroadcastListBadge(list: _draft, size: 48),
                const SizedBox(width: WeftSpace.md),
                Expanded(
                  child: TextField(
                    controller: _name,
                    inputFormatters: const [TabMovesFocusFormatter()],
                    textInputAction: TextInputAction.next,
                    autofocus: widget.list == null,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: l10n.broadcastListName,
                      hintText: l10n.broadcastListNameHint,
                    ),
                  ),
                ),
                const SizedBox(width: WeftSpace.md),
                SizedBox(
                  width: 72,
                  child: TextField(
                    controller: _emoji,
                    inputFormatters: const [TabMovesFocusFormatter()],
                    onChanged: (_) => setState(() {}),
                    textAlign: TextAlign.center,
                    decoration: InputDecoration(
                      labelText: l10n.broadcastListEmoji,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: WeftSpace.lg),
            Text(l10n.broadcastListColour, style: context.text.labelLarge),
            const SizedBox(height: WeftSpace.sm),
            Wrap(
              spacing: WeftSpace.sm,
              runSpacing: WeftSpace.sm,
              children: [
                _Swatch(
                  colour: null,
                  selected: _colour == null,
                  label: l10n.broadcastListColourNone,
                  onTap: () => setState(() => _colour = null),
                ),
                for (var i = 0; i < kBroadcastListColours.length; i++)
                  _Swatch(
                    colour: kBroadcastListColours[i],
                    selected: _colour == kBroadcastListColours[i],
                    label: l10n.broadcastListColourOption(i + 1),
                    onTap: () =>
                        setState(() => _colour = kBroadcastListColours[i]),
                  ),
              ],
            ),
            const SizedBox(height: WeftSpace.xl),
            Row(
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    l10n.broadcastListPeople,
                    style: context.text.labelLarge,
                  ),
                ),
                const SizedBox(width: WeftSpace.sm),
                Expanded(
                  child: Text(
                    l10n.broadcastListMemberCount(_members.length),
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.person_add_alt_rounded),
                  label: Text(l10n.broadcastListAddPeople),
                  onPressed: () => _addPeople(chats),
                ),
              ],
            ),
            for (var i = 0; i < _members.length; i++)
              _MemberTile(
                member: _members[i],
                chat: resolveMember(_members[i], chats),
                onPickNetwork: (network) => setState(
                  () => _members = [
                    for (var j = 0; j < _members.length; j++)
                      j == i ? _members[j].withNetwork(network) : _members[j],
                  ],
                ),
                onRemove: () =>
                    setState(() => _members = [..._members]..removeAt(i)),
              ),
          ],
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.colour,
    required this.selected,
    required this.label,
    required this.onTap,
  });

  final int? colour;
  final bool selected;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fill = colour == null
        ? context.colors.secondaryContainer
        : Color(colour!);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkResponse(
        onTap: onTap,
        radius: 24,
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: fill,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? context.colors.primary : context.palette.border,
              width: selected ? 3 : 1,
            ),
          ),
          child: colour == null
              ? Icon(
                  Icons.format_color_reset_outlined,
                  size: 18,
                  color: context.colors.onSecondaryContainer,
                )
              : null,
        ),
      ),
    );
  }
}

/// One person on the list, the network their copy rides, and the way off.
class _MemberTile extends ConsumerWidget {
  const _MemberTile({
    required this.member,
    required this.chat,
    required this.onPickNetwork,
    required this.onRemove,
  });

  final BroadcastMember member;

  /// Null when none of the person's chats is on this device.
  final Chat? chat;
  final ValueChanged<ChatNetwork> onPickNetwork;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final chat = this.chat;
    final name = chat?.title ?? member.name;
    final network = chat == null ? null : memberNetwork(member, chat);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: WeftAvatar(
        label: name,
        imageUrl: chat?.avatarUrl,
        imageHeaders: ref.watch(mediaHeadersProvider),
        networks: chat?.networks ?? const [],
        size: 40,
      ),
      title: Text(name),
      subtitle: Text(
        network == null
            ? l10n.broadcastListMemberMissing
            : l10n.attachmentPreviewVia(network.label),
        style: chat == null
            ? context.text.bodySmall?.copyWith(color: context.colors.error)
            : null,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (chat != null && network != null && chat.networks.length > 1)
            SendNetworkChip(
              chat: chat,
              current: network,
              onPick: onPickNetwork,
            ),
          IconButton(
            tooltip: l10n.broadcastListRemoveMember(name),
            icon: const Icon(Icons.remove_circle_outline_rounded),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}

/// Every conversation, searchable, with the list's people ticked.
class _PeoplePicker extends ConsumerStatefulWidget {
  const _PeoplePicker({required this.initial});

  final Set<String> initial;

  @override
  ConsumerState<_PeoplePicker> createState() => _PeoplePickerState();
}

class _PeoplePickerState extends ConsumerState<_PeoplePicker> {
  late final Set<String> _picked = {...widget.initial};
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final all =
        (ref.watch(chatsProvider).value ?? const <Chat>[])
            .where((c) => !c.archived && c.sources.isNotEmpty)
            .toList()
          ..sort(
            (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
          );
    // People first: a list is for people, and a group on one is rare.
    final people = [
      for (final c in all)
        if (!c.isGroup) c,
      for (final c in all)
        if (c.isGroup) c,
    ];
    final shown = [
      for (final c in people)
        if (_query.isEmpty || c.title.toLowerCase().contains(_query)) c,
    ];
    final headers = ref.watch(mediaHeadersProvider);

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(l10n.broadcastListAddPeople),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop([
              for (final c in people)
                if (_picked.contains(c.id)) c,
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
                inputFormatters: const [TabMovesFocusFormatter()],
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: l10n.shareSearchChats,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  border: const OutlineInputBorder(
                    borderRadius: WeftRadius.pill,
                  ),
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: shown.length,
                itemBuilder: (context, i) {
                  final chat = shown[i];
                  return CheckboxListTile(
                    value: _picked.contains(chat.id),
                    onChanged: (on) => setState(() {
                      if (on ?? false) {
                        _picked.add(chat.id);
                      } else {
                        _picked.remove(chat.id);
                      }
                    }),
                    secondary: WeftAvatar(
                      label: chat.title,
                      imageUrl: chat.avatarUrl,
                      imageHeaders: headers,
                      networks: chat.networks,
                      size: 40,
                    ),
                    title: Text(chat.title),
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
