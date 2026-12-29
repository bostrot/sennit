import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart' show KnownPhone;

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/phone_search.dart';
import '../../app/providers.dart';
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
    final merges = ref.watch(nameMergesProvider).merges;
    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.nameMergesTitle)),
      body: WeftReadingPane(
        child: merges.isEmpty
            ? const _AllChecked()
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

class _AllChecked extends StatelessWidget {
  const _AllChecked();

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(WeftSpace.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.check_circle_outline_rounded,
            size: 48,
            color: context.colors.primary,
          ),
          const SizedBox(height: WeftSpace.md),
          Text(
            context.l10n.nameMergesDone,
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
                otherName: chat.displayName == name ? null : chat.displayName,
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

class _ChatRow extends StatelessWidget {
  const _ChatRow({
    required this.chat,
    required this.address,
    required this.otherName,
    required this.renamedFrom,
  });

  final NetworkHandle chat;
  final String address;

  /// What they are called on this network, where that is another name.
  final String? otherName;
  final String? renamedFrom;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final quiet = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.md),
      child: MergeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: WeftSpace.xxs),
              child: NetworkGlyph(
                network: chat.network,
                size: 20,
                semanticsLabel: '',
              ),
            ),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    otherName == null
                        ? chat.network.label
                        : l10n.mergeHandleLabel(otherName!, chat.network.label),
                    style: context.text.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(address, style: quiet),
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
          ],
        ),
      ),
    );
  }
}
