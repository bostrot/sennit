import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/broadcast_lists.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../chat/chat_view.dart' show chatRoute;
import '../share/share_target_sheet.dart';
import 'broadcast_list_editor.dart';

/// The user's broadcast lists — "Family", "Neighbours", "Project X" — and
/// what was recently sent to several people at once.
///
/// A list is only a shortcut for ticking the same chats again: sending from
/// one opens "Message several chats" with its people already ticked, and
/// each of them still gets their own private message.
class BroadcastListsScreen extends ConsumerWidget {
  const BroadcastListsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final lists = ref.watch(broadcastListsProvider);
    final records = ref.watch(broadcastRecordsProvider);

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.broadcastListsTitle)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => unawaited(showBroadcastListEditor(context)),
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.broadcastListNew),
      ),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.only(bottom: WeftSpace.fabClearance),
          children: [
            Padding(
              padding: const EdgeInsets.all(WeftSpace.lg),
              child: Text(
                lists.isEmpty
                    ? l10n.broadcastListsEmpty
                    : l10n.broadcastListsIntro,
                style: context.text.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
            for (final list in lists)
              ListTile(
                leading: BroadcastListBadge(list: list),
                title: Text(list.name),
                subtitle: Text(
                  l10n.broadcastListMemberCount(list.members.length),
                ),
                onTap: () =>
                    unawaited(showBroadcastListEditor(context, list: list)),
                trailing: IconButton(
                  tooltip: l10n.broadcastListSendTo(list.name),
                  icon: const Icon(Icons.send_rounded),
                  onPressed: list.members.isEmpty
                      ? null
                      : () =>
                            unawaited(showSendToManySheet(context, list: list)),
                ),
              ),
            if (records.isNotEmpty) ...[
              const Divider(),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  WeftSpace.lg,
                  WeftSpace.md,
                  WeftSpace.lg,
                  WeftSpace.xs,
                ),
                child: Semantics(
                  header: true,
                  child: Text(
                    l10n.broadcastSentRecently,
                    style: context.text.labelLarge?.copyWith(
                      color: context.colors.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              for (final record in records)
                ListTile(
                  leading: const Icon(Icons.campaign_outlined),
                  title: Text(broadcastRecordTitle(context, record)),
                  subtitle: Text(
                    broadcastRecordSubtitle(context, record),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () =>
                      unawaited(showBroadcastRecordSheet(context, record)),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// "Sent to Family", or "Sent to 3 chats" for chats ticked one by one.
String broadcastRecordTitle(BuildContext context, BroadcastRecord record) {
  final name = record.listName;
  return name == null
      ? context.l10n.shareSentToAll(record.deliveries.length)
      : context.l10n.broadcastRecordTitle(name);
}

/// What went, how much of it arrived, and when.
String broadcastRecordSubtitle(BuildContext context, BroadcastRecord record) {
  final l10n = context.l10n;
  return [
    if (record.text.isNotEmpty) record.text.replaceAll('\n', ' '),
    if (record.files > 0) l10n.shareFileCount(record.files),
    l10n.broadcastRecordDelivered(
      record.delivered,
      record.deliveries.length,
      DateFormat.yMMMd().addClock().format(record.sentAt),
    ),
  ].join(' · ');
}

/// Where one recorded broadcast went, each chat a tap away.
///
/// Replies come back in those chats, not here: this is only the list of
/// doors.
Future<void> showBroadcastRecordSheet(
  BuildContext context,
  BroadcastRecord record,
) {
  return showWeftPanel<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _RecordSheet(record: record),
  );
}

class _RecordSheet extends ConsumerWidget {
  const _RecordSheet({required this.record});

  final BroadcastRecord record;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    return WeftDraggableSheet(
      initialSize: 0.6,
      builder: (context, controller) => ListView(
        controller: controller,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: WeftSpace.xl,
              vertical: WeftSpace.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  broadcastRecordTitle(context, record),
                  style: context.text.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: WeftSpace.xs),
                Text(
                  broadcastRecordSubtitle(context, record),
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          for (final delivery in record.deliveries)
            _DeliveryTile(
              delivery: delivery,
              chat: chats.firstWhereOrNull(
                (c) => c.roomIds.contains(delivery.room),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(WeftSpace.lg),
            child: TextButton.icon(
              icon: const Icon(Icons.delete_outline_rounded),
              label: Text(l10n.broadcastRecordForget),
              onPressed: () {
                ref.read(broadcastListStoreProvider).forgetRecord(record.id);
                Navigator.of(context).pop();
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _DeliveryTile extends ConsumerWidget {
  const _DeliveryTile({required this.delivery, required this.chat});

  final BroadcastDelivery delivery;
  final Chat? chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final chat = this.chat;
    final name = chat?.title ?? delivery.name;
    return ListTile(
      leading: WeftAvatar(
        label: name,
        imageUrl: chat?.avatarUrl,
        imageHeaders: ref.watch(mediaHeadersProvider),
        networks: chat?.networks ?? const [],
        bridge: chat?.soleBridge,
        size: 40,
      ),
      title: Text(name),
      subtitle: Text(
        delivery.sent ? l10n.broadcastStateSent : l10n.broadcastStateFailed,
        style: delivery.sent
            ? null
            : context.text.bodySmall?.copyWith(color: context.colors.error),
      ),
      trailing: chat == null ? null : const Icon(Icons.chevron_right_rounded),
      onTap: chat == null ? null : () => openBroadcastChat(context, chat.id),
    );
  }
}

/// Opens [chatId] over the inbox, leaving the sheet it was tapped in.
void openBroadcastChat(BuildContext context, String chatId) {
  final navigator = Navigator.of(context, rootNavigator: true);
  Navigator.of(context).pop();
  unawaited(navigator.push(chatRoute(chatId)));
}

/// A list's emoji, or its first letter, on its colour.
class BroadcastListBadge extends StatelessWidget {
  const BroadcastListBadge({super.key, required this.list, this.size = 40});

  final BroadcastList list;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colour = list.color;
    final background = colour == null
        ? context.colors.secondaryContainer
        : Color(colour);
    final foreground = colour == null
        ? context.colors.onSecondaryContainer
        : (ThemeData.estimateBrightnessForColor(background) == Brightness.dark
              ? Colors.white
              : Colors.black);
    final emoji = list.emoji;
    final initial = list.name.trim().characters.firstOrNull?.toUpperCase();
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: background, shape: BoxShape.circle),
        child: Text(
          emoji ?? initial ?? '#',
          style: TextStyle(
            fontSize: size * (emoji == null ? 0.42 : 0.5),
            color: foreground,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
