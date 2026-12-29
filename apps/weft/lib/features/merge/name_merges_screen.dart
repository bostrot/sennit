import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart' show KnownPhone;

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/phone_search.dart';
import '../../app/providers.dart';
import '../../app/single_chat.dart';
import '../../data/name_merges.dart';
import '../../services/account/account_deletion.dart' show ownUserIdProvider;
import 'merge_screen.dart' show addressToShow;

/// The contacts whose chats were merged by name alone, for the user to say of
/// each whether it is one person. Leaving it changes nothing.
class NameMergesScreen extends ConsumerWidget {
  const NameMergesScreen({super.key});

  static const laterKey = ValueKey('name-merges-later');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final (:merges, :complete) = ref.watch(nameMergesProvider);
    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.nameMergesTitle)),
      body: WeftReadingPane(
        child: merges.isEmpty
            ? _NothingLeft(complete: complete)
            : ListView.builder(
                padding: const EdgeInsets.all(WeftSpace.lg),
                itemCount: merges.length + 1,
                itemBuilder: (context, index) => index == 0
                    ? Padding(
                        padding: const EdgeInsets.only(bottom: WeftSpace.lg),
                        child: Text(
                          l10n.nameMergesIntro,
                          style: context.text.bodyMedium?.copyWith(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
                      )
                    : _NameMergeCard(
                        key: ValueKey(merges[index - 1].contactId),
                        merge: merges[index - 1],
                      ),
              ),
      ),
      bottomNavigationBar: merges.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(WeftSpace.sm),
                child: TextButton(
                  key: laterKey,
                  onPressed: () {
                    showWeftMessage(context, l10n.nameMergesLaterHint);
                    Navigator.of(context).maybePop();
                  },
                  child: Text(l10n.nameMergesLater),
                ),
              ),
            ),
    );
  }
}

class _NothingLeft extends StatelessWidget {
  const _NothingLeft({required this.complete});

  /// Whether that is all: the server may not have answered about some yet.
  final bool complete;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(WeftSpace.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            complete
                ? Icons.check_circle_outline_rounded
                : Icons.hourglass_empty_rounded,
            size: 48,
            color: complete
                ? context.colors.primary
                : context.colors.onSurfaceVariant,
          ),
          const SizedBox(height: WeftSpace.md),
          Text(
            complete
                ? context.l10n.nameMergesDone
                : context.l10n.nameMergesUnchecked,
            textAlign: TextAlign.center,
            style: context.text.titleMedium,
          ),
          const SizedBox(height: WeftSpace.lg),
          FilledButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: Text(context.l10n.commonDone),
          ),
        ],
      ),
    ),
  );
}

class _NameMergeCard extends ConsumerWidget {
  const _NameMergeCard({super.key, required this.merge});

  final NameMerge merge;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final ownId = ref.watch(ownUserIdProvider);
    // The name the chat list has for them, which may be a nickname.
    final rooms = {for (final chat in merge.chats) chat.roomId};
    final shown = (ref.watch(chatsProvider).value ?? const <Chat>[])
        .where((chat) => chat.roomIds.any(rooms.contains))
        .firstOrNull;
    final name = shown?.title ?? merge.name;

    void separate() {
      final source = _source(ref);
      if (source == null) return;
      final before = source.separateNameMerge(merge);
      _said(context, l10n.nameMergesSeparated(name), () {
        source.restoreNameMerge(before);
      });
    }

    void keep() {
      final source = _source(ref);
      if (source == null) return;
      source.keepNameMerge(merge);
      _said(context, l10n.nameMergesKept(name), () {
        source.restoreNameMerge(merge.decisions);
      });
    }

    return Card(
      margin: const EdgeInsets.only(bottom: WeftSpace.md),
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                WeftAvatar(
                  label: name,
                  imageUrl: shown?.avatarUrl,
                  imageHeaders: ref.watch(mediaHeadersProvider),
                  size: 40,
                ),
                const SizedBox(width: WeftSpace.md),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      name,
                      style: context.text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: WeftSpace.md),
            for (final chat in merge.chats)
              _ChatRow(
                chat: chat,
                address: _addressOf(chat, ownId),
                renamedFrom: merge.renamed[chat.id],
              ),
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: WeftSpace.sm,
                runSpacing: WeftSpace.xs,
                children: [
                  NamedButton(
                    label: l10n.nameMergesSeparateSemantics(name),
                    onPressed: separate,
                    child: OutlinedButton(
                      onPressed: separate,
                      child: Text(l10n.nameMergesSeparate),
                    ),
                  ),
                  NamedButton(
                    label: l10n.nameMergesKeepSemantics(name),
                    onPressed: keep,
                    child: OutlinedButton(
                      onPressed: keep,
                      child: Text(l10n.nameMergesKeep),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static NameMergeSource? _source(WidgetRef ref) =>
      switch (ref.read(chatRepositoryProvider)) {
        final NameMergeSource source => source,
        _ => null,
      };

  /// One at a time: the answer just given is the one to take back.
  static void _said(BuildContext context, String what, VoidCallback undo) {
    ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();
    showWeftMessage(
      context,
      what,
      action: SnackBarAction(
        label: context.l10n.nameMergesUndo,
        onPressed: undo,
      ),
      persist: false,
    );
  }

  /// The number behind [chat], or else its address: what tells two people of
  /// one name apart.
  static String _addressOf(NetworkHandle chat, String? ownId) {
    if (handlePhone(chat) case final number?) {
      return isolatedNumber(KnownPhone.international(number));
    }
    // l10n-ignore: an account's address, kept left to right.
    return '\u2066${addressToShow(chat, ownId: ownId) ?? chat.remoteId}\u2069';
  }
}

class _ChatRow extends ConsumerWidget {
  const _ChatRow({
    required this.chat,
    required this.address,
    required this.renamedFrom,
  });

  final NetworkHandle chat;
  final String address;
  final String? renamedFrom;

  static const double _face = 40;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final quiet = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final name = _ownName(chat);
    final picture = chat.network == ChatNetwork.sms ? null : chat.avatarUrl;
    final username = ref.watch(nameMergeUsernameProvider(chat)).value;
    final last = ref.watch(nameMergeLastMessageProvider(chat));
    final opener = ref.watch(singleChatOpenerProvider);
    final roomId = chat.roomId;
    final open = opener == null || roomId == null
        ? null
        : () => opener(
            context,
            SingleChat(
              roomId: roomId,
              network: chat.network,
              name: name ?? chat.network.label,
              address: address,
              avatarUrl: picture,
            ),
          );
    return MergeSemantics(
      child: Semantics(
        button: open != null,
        onTapHint: open == null ? null : l10n.todoOpenChat,
        child: InkWell(
          onTap: open,
          borderRadius: BorderRadius.circular(WeftSpace.md),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                WeftAvatar(
                  label: name ?? chat.network.label,
                  imageUrl: picture,
                  imageHeaders: ref.watch(mediaHeadersProvider),
                  networks: [chat.network],
                  size: _face,
                  semanticsLabel: '',
                ),
                const SizedBox(width: WeftSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (name != null)
                        Text(
                          name,
                          // They chose it; it must not push the rest away.
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.text.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (username != null)
                        // l10n-ignore: a user name, kept left to right.
                        Text('\u2066@$username\u2069', style: quiet),
                      Text(
                        networkAddress(chat.network, address),
                        style: context.text.bodySmall?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                      if (last != null)
                        Text(
                          // l10n-ignore: a date and the message's own words.
                          '${_day(last.timestamp, ref.watch(clockProvider)())} · ${messageLine(context, last)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: quiet,
                        ),
                      if (renamedFrom case final before?)
                        Padding(
                          padding: const EdgeInsets.only(top: WeftSpace.xs),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.warning_amber_rounded,
                                size: 20,
                                color: context.colors.error,
                              ),
                              const SizedBox(width: WeftSpace.xs),
                              Expanded(
                                child: Text(
                                  l10n.nameMergesRenamed(before),
                                  style: context.text.bodyMedium?.copyWith(
                                    color: context.colors.error,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (open != null)
                  SizedBox(
                    height: _face,
                    child: Icon(
                      Icons.chevron_right_rounded,
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _day(DateTime at, DateTime now) {
    final day = at.toLocal();
    return (day.year == now.toLocal().year
            ? DateFormat.MMMd()
            : DateFormat.yMMMd())
        .format(day);
  }

  /// What they call themselves on the network. Null where that is only the
  /// number or id again, and for a text message: its names and pictures come
  /// from the address book.
  static String? _ownName(NetworkHandle chat) {
    if (chat.network == ChatNetwork.sms) return null;
    String bare(String text) =>
        text.toLowerCase().replaceAll(RegExp(r'[\s+()_.\-]'), '');
    final name = chat.displayName?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
    final id = bare(chat.remoteId);
    return name.isEmpty || id.isNotEmpty && bare(name).contains(id)
        ? null
        : name;
  }
}
