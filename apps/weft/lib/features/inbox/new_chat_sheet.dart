import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart' show KnownPhone, normalizePhone;
import 'package:weft_store/weft_store.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/note_to_self_providers.dart';
import '../../app/phone_search.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';
import '../../services/contacts/device_contacts.dart';
import '../chat/chat_view.dart';
import '../share/share_target_sheet.dart';

/// Starts a conversation — from a readable list of people, not a form.
///
/// The list is who the user already talks to (their existing conversations,
/// by name and face) plus the device address book when they opted into it,
/// searchable together. Identifiers stay out of sight: a Matrix id or a raw
/// number lives behind the one "By ID or number" row at the bottom for the
/// rare person no list has.
Future<void> showNewChatSheet(BuildContext context, WidgetRef ref) {
  return Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const NewChatScreen()));
}

class NewChatScreen extends ConsumerStatefulWidget {
  const NewChatScreen({super.key});

  @override
  ConsumerState<NewChatScreen> createState() => _NewChatScreenState();
}

class _NewChatScreenState extends ConsumerState<NewChatScreen> {
  final _search = TextEditingController();
  bool _openingNote = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final repository = ref.watch(chatRepositoryProvider);
    final query = _search.text.trim().toLowerCase();

    final phones = ref.watch(phoneMatchesProvider(query));

    // People the user already talks to: their DM conversations, by name or
    // number.
    final chats =
        (ref.watch(chatsProvider).value ?? const <Chat>[])
            .where(
              (c) =>
                  !c.isGroup &&
                  !c.isNoteToSelf &&
                  !c.archived &&
                  !repository.serviceChatIds.contains(c.id) &&
                  !c.title.toLowerCase().contains('status broadcast') &&
                  (query.isEmpty ||
                      c.title.toLowerCase().contains(query) ||
                      phones.containsKey(c.id)),
            )
            .toList()
          ..sort(
            (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
          );

    // The address book, minus the people already covered above. The cache is
    // the one the address-book-names preference maintains; without that
    // preference the section simply is not there.
    final knownTitles = {for (final c in chats) c.title.toLowerCase()};
    Map<String, Object?>? contactsJson;
    try {
      contactsJson = ref
          .read(storesProvider)
          .settings
          .getJson(kContactNamesCacheKey);
    } on Object {
      contactsJson = null;
    }
    final fromBook = <(String name, String phone, KnownPhone? found)>[];
    if (contactsJson != null) {
      final seen = <String>{};
      final numbers = searchNumbers(ref, contactsJson.keys, query);
      for (final entry in contactsJson.entries) {
        final name = entry.value;
        if (name is! String || name.trim().isEmpty) continue;
        final lower = name.toLowerCase();
        final found = numbers[entry.key];
        if (query.isNotEmpty && !lower.contains(query) && found == null) {
          continue;
        }
        // After the query: any of somebody's numbers may be the one typed.
        if (knownTitles.contains(lower) || !seen.add(lower)) continue;
        fromBook.add((name, entry.key, found));
      }
      fromBook.sort((a, b) => a.$1.toLowerCase().compareTo(b.$1.toLowerCase()));
    }

    final headers = ref.watch(mediaHeadersProvider);

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.newChatTitle)),
      body: WeftReadingPane(
        maxWidth: 560,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.sm,
                WeftSpace.lg,
                WeftSpace.sm,
              ),
              child: TextField(
                controller: _search,
                inputFormatters: const [TabMovesFocusFormatter()],
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: l10n.newChatSearchHint,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            if (_offersNoteToSelf(query))
              ListTile(
                key: const ValueKey('new-chat-note-to-self'),
                leading: const Icon(Icons.sticky_note_2_rounded),
                title: Text(l10n.noteToSelfTitle),
                subtitle: Text(l10n.noteToSelfSubtitle),
                trailing: _openingNote
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                onTap: _openingNote ? null : () => unawaited(_openNote()),
              ),
            ListTile(
              leading: const Icon(Icons.group_add_rounded),
              title: Text(l10n.newChatNewGroup),
              onTap: () => unawaited(_newGroup(context, ref)),
            ),
            ListTile(
              leading: const Icon(Icons.forward_to_inbox_rounded),
              title: Text(l10n.sendToManyTitle),
              subtitle: Text(l10n.sendToManySubtitle),
              onTap: () {
                // Over the inbox rather than over this screen: once sent, the
                // user is back where they started.
                final navigator = Navigator.of(context)..pop();
                unawaited(showSendToManySheet(navigator.context));
              },
            ),
            if (chats.isNotEmpty)
              _header(context, l10n.newChatYourConversations),
            for (final chat in chats)
              ListTile(
                leading: WeftAvatar(
                  label: chat.title,
                  imageUrl: chat.avatarUrl,
                  imageHeaders: headers,
                  networks: chat.networks,
                  bridge: chat.soleBridge,
                  size: 40,
                ),
                title: Text(chat.title),
                subtitle: _note(
                  phoneMatchNote(l10n, phones[chat.id], chat.title),
                ),
                onTap: () =>
                    Navigator.of(context).pushReplacement(chatRoute(chat.id)),
              ),
            if (fromBook.isNotEmpty)
              _header(context, l10n.newChatFromAddressBook),
            for (final (name, phone, found) in fromBook)
              ListTile(
                leading: WeftAvatar(label: name, size: 40),
                title: Text(name),
                // The section says where the number comes from.
                subtitle: _note(found == null ? null : isolatedNumber(found)),
                onTap: () => unawaited(_startWithNumber(name, phone)),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.alternate_email_rounded),
              title: Text(l10n.newChatByIdTitle),
              subtitle: Text(l10n.newChatByIdSubtitle),
              onTap: () => unawaited(_newDirectChat(context, ref)),
            ),
            const SizedBox(height: WeftSpace.xl),
          ],
        ),
      ),
    );
  }

  /// Always there, and while searching found by what it is called, by the
  /// nickname the user gave it, or by the user's own name.
  bool _offersNoteToSelf(String query) {
    if (ref.watch(noteToSelfOpenerProvider) == null) return false;
    final names = ref.watch(ownNamesProvider).value ?? const <String>[];
    if (query.isEmpty) return true;
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    return [
      context.l10n.noteToSelfTitle,
      ...names,
      for (final chat in chats)
        if (chat.isNoteToSelf) chat.title,
    ].any((name) => name.toLowerCase().contains(query));
  }

  Future<void> _openNote() async {
    final l10n = context.l10n;
    setState(() => _openingNote = true);
    try {
      final chatId = await ref
          .read(noteToSelfOpenerProvider)!
          .openNoteToSelf(name: l10n.noteToSelfTitle);
      if (!mounted) return;
      unawaited(Navigator.of(context).pushReplacement(chatRoute(chatId)));
    } on Object catch (error) {
      debugPrint('weft: note to self not opened: ${error.runtimeType}');
      if (!mounted) return;
      setState(() => _openingNote = false);
      showWeftMessage(context, l10n.noteToSelfFailed);
    }
  }

  /// The number a row was found by.
  Widget? _note(String? text) => text == null
      ? null
      : Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);

  Widget _header(BuildContext context, String title) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(
      WeftSpace.lg,
      WeftSpace.lg,
      WeftSpace.lg,
      WeftSpace.xs,
    ),
    child: Text(
      title,
      style: context.text.labelLarge?.copyWith(
        color: context.colors.onSurfaceVariant,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  /// A person from the address book: pick the bridge, ask its bot for the
  /// portal. The name stays on screen; the number never has to be.
  Future<void> _startWithNumber(String name, String phone) async {
    final repository = ref.read(chatRepositoryProvider);
    final bridged = repository.availableNetworks
        .where(
          (n) =>
              n != ChatNetwork.matrix &&
              n != ChatNetwork.sms &&
              n != ChatNetwork.unknown,
        )
        .toList();
    if (bridged.isEmpty) {
      showWeftMessage(context, context.l10n.newChatNoBridgeForPerson(name));
      return;
    }

    final network = bridged.length == 1
        ? bridged.single
        : await showWeftPanel<ChatNetwork>(
            context: context,
            showDragHandle: true,
            builder: (sheet) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(WeftSpace.md),
                    child: Text(
                      context.l10n.newChatReachOver(name),
                      style: context.text.titleSmall,
                    ),
                  ),
                  for (final n in bridged)
                    ListTile(
                      leading: Icon(
                        Icons.circle,
                        size: 14,
                        color: context.palette.networkColor(n),
                      ),
                      title: Text(n.label),
                      onTap: () => Navigator.of(sheet).pop(n),
                    ),
                ],
              ),
            ),
          );
    if (network == null || !mounted) return;

    // A plus in front of a number saved without its country would make it
    // somebody else's; the network reads it in the user's own country.
    final set = ref
        .read(storesProvider)
        .settings
        .getString(WeftSettings.defaultCountryCode)
        ?.trim();
    final country = set == null || set.isEmpty ? null : set;
    final sent = await repository.startBridgeChat(
      network,
      country == null && phone.length < 12
          ? phone
          : normalizePhone(phone, defaultCountryCode: country) ?? phone,
    );
    if (!mounted) return;
    showWeftMessage(
      context,
      sent
          ? context.l10n.newChatBridgeAsked(network.label, name)
          : context.l10n.newChatNoBridgeConnected(network.label),
    );
  }
}

Future<void> _newDirectChat(BuildContext context, WidgetRef ref) async {
  final repository = ref.read(chatRepositoryProvider);
  final bridged = repository.availableNetworks
      .where(
        (n) =>
            n != ChatNetwork.matrix &&
            n != ChatNetwork.sms &&
            n != ChatNetwork.unknown,
      )
      .toList();

  final input = TextEditingController();
  var network = bridged.firstOrNull;
  final result = await showDialog<(String, ChatNetwork?)>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, setState) {
        final text = input.text.trim();
        final isMatrixId = text.startsWith('@') && text.contains(':');
        return AlertDialog(
          title: Text(dialog.l10n.newChatTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: input,
                inputFormatters: const [TabMovesFocusFormatter()],
                autofocus: true,
                autocorrect: false,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: dialog.l10n.newChatIdentifierLabel,
                  // SimpleX has no ids or numbers; only a link reaches
                  // anyone there.
                  hintText: network == ChatNetwork.simplex && !isMatrixId
                      ? dialog.l10n.newChatSimplexLinkHint
                      : dialog.l10n.newChatIdentifierHint,
                ),
              ),
              if (!isMatrixId && bridged.isNotEmpty) ...[
                const SizedBox(height: WeftSpace.md),
                Text(
                  dialog.l10n.newChatBridgeChoicePrompt,
                  style: Theme.of(dialog).textTheme.bodySmall,
                ),
                const SizedBox(height: WeftSpace.xs),
                Wrap(
                  spacing: WeftSpace.sm,
                  children: [
                    for (final n in bridged)
                      ChoiceChip(
                        label: Text(
                          n.isExperimental
                              ? dialog.l10n.networkExperimentalLabel(n.label)
                              : n.label,
                        ),
                        selected: network == n,
                        onSelected: (_) => setState(() => network = n),
                      ),
                  ],
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(),
              child: Text(dialog.l10n.commonCancel),
            ),
            FilledButton(
              onPressed: text.isEmpty
                  ? null
                  : () => Navigator.of(
                      dialog,
                    ).pop((text, isMatrixId ? null : network)),
              child: Text(dialog.l10n.commonStart),
            ),
          ],
        );
      },
    ),
  );
  Future<void>.delayed(const Duration(seconds: 1), input.dispose);
  if (result == null || !context.mounted) return;
  final (identifier, via) = result;

  if (via == null) {
    // Matrix: the room exists as soon as the call returns; open it.
    try {
      final chatId = await repository.createDirectChat(identifier);
      if (chatId == null || !context.mounted) return;
      unawaited(pushChat(Navigator.of(context), chatId));
    } on Object catch (error) {
      if (context.mounted) {
        showWeftMessage(context, context.l10n.newChatFailed('$error'));
      }
    }
    return;
  }

  // Bridged: the bot resolves the number and the portal arrives by sync.
  final sent = await repository.startBridgeChat(via, identifier);
  if (!context.mounted) return;
  showWeftMessage(
    context,
    sent
        ? context.l10n.newChatBridgeAsked(via.label, identifier)
        : context.l10n.newChatNoBridgeConnected(via.label),
  );
}

Future<void> _newGroup(BuildContext context, WidgetRef ref) async {
  final repository = ref.read(chatRepositoryProvider);
  // People this account can invite to a Matrix room: matrix-native handles.
  final candidates = repository.identityGraph.handles
      .where(
        (h) => h.network == ChatNetwork.matrix && h.matrixUserId.isNotEmpty,
      )
      .toList();

  final name = TextEditingController();
  final manual = TextEditingController();
  final selected = <String>{};
  final result = await showDialog<(String, List<String>)>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, setState) => AlertDialog(
        title: Text(dialog.l10n.newChatNewGroup),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: name,
                  textCapitalization: TextCapitalization.sentences,
                  inputFormatters: const [TabMovesFocusFormatter()],
                  autofocus: true,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: dialog.l10n.newGroupNameLabel,
                  ),
                ),
                const SizedBox(height: WeftSpace.md),
                if (candidates.isNotEmpty) ...[
                  Text(
                    dialog.l10n.newGroupInvite,
                    style: Theme.of(dialog).textTheme.bodySmall,
                  ),
                  for (final handle in candidates)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        handle.displayName ?? handle.matrixUserId,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      value: selected.contains(handle.matrixUserId),
                      onChanged: (checked) => setState(() {
                        if (checked == true) {
                          selected.add(handle.matrixUserId);
                        } else {
                          selected.remove(handle.matrixUserId);
                        }
                      }),
                    ),
                ],
                TextField(
                  controller: manual,
                  inputFormatters: const [TabMovesFocusFormatter()],
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: dialog.l10n.newGroupMoreIdsLabel,
                    hintText: dialog.l10n.newGroupMoreIdsHint,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(),
            child: Text(dialog.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: name.text.trim().isEmpty
                ? null
                : () => Navigator.of(dialog).pop((
                    name.text.trim(),
                    [
                      ...selected,
                      ...manual.text
                          .split(',')
                          .map((id) => id.trim())
                          .where(
                            (id) => id.startsWith('@') && id.contains(':'),
                          ),
                    ],
                  )),
            child: Text(dialog.l10n.commonCreate),
          ),
        ],
      ),
    ),
  );
  Future<void>.delayed(const Duration(seconds: 1), () {
    name.dispose();
    manual.dispose();
  });
  if (result == null || !context.mounted) return;

  try {
    final chatId = await repository.createGroupChat(result.$1, result.$2);
    if (chatId == null || !context.mounted) return;
    unawaited(pushChat(Navigator.of(context), chatId));
  } on Object catch (error) {
    if (context.mounted) {
      showWeftMessage(context, context.l10n.newGroupFailed('$error'));
    }
  }
}
