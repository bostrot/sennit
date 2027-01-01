import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/single_chat.dart';
import '../../data/name_merges.dart';
import '../../services/account/account_deletion.dart' show ownUserIdProvider;

/// One chat of a contact and whose it is: their own picture and name on that
/// network, the network with the number or id, and the last message. The name
/// is theirs to choose, so it never stands without the line under it.
class NameMergeChat extends ConsumerWidget {
  const NameMergeChat({super.key, required this.chat, required this.merge});

  final NetworkHandle chat;

  /// The contact it is in.
  final NameMerge merge;

  static const double face = 40;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final quiet = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final name = ownNameOf(chat);
    final username = ref.watch(nameMergeUsernameProvider(chat)).value;
    final last = ref.watch(nameMergeLastMessageProvider(chat));
    final address = accountAddress(chat, ownId: ref.watch(ownUserIdProvider));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        WeftAvatar(
          label: name ?? chat.network.label,
          imageUrl: ownPictureOf(chat),
          imageHeaders: ref.watch(mediaHeadersProvider),
          networks: [chat.network],
          size: face,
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
              if (merge.unanswered.contains(chat.id))
                Text(l10n.nameMergesNeverAnswered, style: quiet),
              if (merge.renamed[chat.id] case final before?)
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
    );
  }

  static String _day(DateTime at, DateTime now) {
    final day = at.toLocal();
    return (day.year == now.toLocal().year
            ? DateFormat.MMMd()
            : DateFormat.yMMMd())
        .format(day);
  }
}

/// Their own picture. None for a text message: its pictures and names come
/// from the address book.
String? ownPictureOf(NetworkHandle chat) =>
    chat.network == ChatNetwork.sms ? null : chat.avatarUrl;

/// What they call themselves on the network. Null where that is only the
/// number or id again, and for a text message: its names and pictures come
/// from the address book.
String? ownNameOf(NetworkHandle chat) {
  if (chat.network == ChatNetwork.sms) return null;
  String bare(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'[\s+()_.\-]'), '');
  final name = chat.displayName?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
  final id = bare(chat.remoteId);
  return name.isEmpty || id.isNotEmpty && bare(name).contains(id) ? null : name;
}
