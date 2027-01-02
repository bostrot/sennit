import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../data/name_merges.dart';
import '../services/contacts/separated_chats.dart';
import 'chat_state_carrier.dart';
import 'draft_providers.dart';
import 'localisation.dart';
import 'providers.dart';
import 'stores.dart';

/// A merged chat that came apart on a device that did not say who left, while
/// something of it waits for the one who is the contact.
typedef WaitingSeparation = ({
  /// The id the merged chat had.
  String id,

  /// Who of it is here now.
  List<Chat> chats,

  /// What was typed for it and not sent.
  String? text,
});

/// Those the user can be asked about. Nothing waits for good: the answer ends
/// it, and so does the word of the other device or another merge.
final waitingSeparationsProvider = Provider<List<WaitingSeparation>>((ref) {
  ref
    ..watch(settingsRevisionProvider)
    ..watch(draftsProvider);
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return const [];
  final waiting = SeparatedChats(settings).waiting;
  if (waiting.isEmpty ||
      ref.watch(chatRepositoryProvider) is! SeparationAnswerer) {
    return const [];
  }
  final carrier = ref.watch(chatStateCarrierProvider);
  return [
    for (final MapEntry(key: id, value: rooms) in waiting.entries)
      if (carrier.read(id) case final state when state != const ChatState())
        if ([
              for (final chat in chats)
                if (chat.roomIds.any(rooms.contains)) chat,
            ]
            case final there when there.isNotEmpty)
          (id: id, chats: there, text: state.draft),
  ];
});

/// Asks who of [waiting] the contact is. Whoever it is gets what waits, and
/// the others go on with what is their own.
Future<void> askWhoStays(
  BuildContext context,
  WidgetRef ref,
  WaitingSeparation waiting,
) async {
  final l10n = context.l10n;
  final carrier = ref.read(chatStateCarrierProvider);
  final chat = await pickSeparated(
    context,
    ref,
    title: waiting.text == null ? l10n.separatedAskRest : l10n.separatedAskText,
    body: waiting.text == null
        ? l10n.separatedAskBody
        : '${l10n.separatedAskBody}\n\n${waiting.text}',
    chats: waiting.chats,
    nobody: () => waiting.text == null
        ? carrier.dropWaiting(waiting.id)
        : carrier.dropWaitingText(waiting.id),
  );
  if (chat == null || !context.mounted) return;
  if (ref.read(chatRepositoryProvider) case final SeparationAnswerer source) {
    source.sayWhoStays(waiting.id, chat.roomIds.toSet());
  }
}

/// Lets the user tap one of [chats], told apart by their network and address:
/// they may well have one name.
Future<Chat?> pickSeparated(
  BuildContext context,
  WidgetRef ref, {
  required String title,
  required List<Chat> chats,
  String? body,
  VoidCallback? nobody,
}) {
  final addresses = {
    for (final handle in ref.read(chatRepositoryProvider).identityGraph.handles)
      ?handle.roomId: handle.phoneE164 ?? handle.matrixUserId,
  };
  return showDialog<Chat>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 360,
        child: ListView(
          shrinkWrap: true,
          children: [
            if (body != null)
              Padding(
                padding: const EdgeInsets.only(bottom: WeftSpace.sm),
                child: Text(body),
              ),
            for (final chat in chats)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: NetworkGlyph(
                  network: chat.networks.firstOrNull ?? ChatNetwork.unknown,
                  size: 28,
                ),
                title: Text(chat.title),
                subtitle: switch ([
                  for (final room in chat.roomIds) ?addresses[room],
                ]) {
                  [] => null,
                  // l10n-ignore: addresses alone, kept left to right.
                  final found => Text('\u2066${found.join(', ')}\u2069'),
                },
                onTap: () => Navigator.of(context).pop(chat),
              ),
          ],
        ),
      ),
      actions: [
        if (nobody != null)
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              nobody();
            },
            child: Text(context.l10n.separatedAskNobody),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.commonCancel),
        ),
      ],
    ),
  );
}

/// Asks whether something goes to [name], who was one of several in a chat
/// that came apart.
Future<bool> confirmSendTo(BuildContext context, String name) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.chatChangedSendTitle(name)),
        content: Text(context.l10n.chatChangedSendBody(name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.commonSend),
          ),
        ],
      ),
    ) ??
    false;
