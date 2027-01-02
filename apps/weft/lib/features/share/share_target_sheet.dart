import 'dart:async';

import 'package:clock/clock.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart' show KnownPhone;
import 'package:weft_share/weft_share.dart';

import '../../app/a11y.dart';
import '../../app/intents.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/message_scheduler.dart';
import '../../app/phone_search.dart';
import '../../app/providers.dart';
import '../../app/schedule_time_picker.dart';
import '../../app/session_providers.dart' show kRemoteClient;
import '../../app/share_providers.dart';
import '../../services/attachments/send_attachments.dart';
import '../../app/broadcast_lists.dart';
import '../../data/chat_repository.dart';
import '../../data/formatted_text_sender.dart';
import '../../services/attachments/attachment_picker.dart';
import '../../services/broadcast/broadcast_sender.dart';
import '../../services/schedule/scheduled_actions.dart';
import '../broadcast/broadcast_list_editor.dart';
import '../broadcast/broadcast_lists_screen.dart';
import '../chat/attachment_preview_sheet.dart';
import '../chat/send_network_chip.dart';

/// "Share to Sennit": pick the conversation the shared content goes to.
///
/// Text and files take the same route out — `send` and
/// `sendAttachment`, exactly as the composer calls them — so a share is the
/// composer's send path with the picker replaced by an intent. What is different
/// is that the files arrive as `content://` URIs the app cannot open, which is
/// why the sheet resolves them the moment it opens rather than at the tap: a
/// 200 MB video has to be turned away *before* the user has chosen who to send
/// it to, not after.
///
/// Two steps, not one. Choosing the conversation and confirming the send are
/// separate because three things have to happen between them and none of them
/// fits on a list row: the caption can be edited, a merged chat's outgoing
/// network can be picked per target, and several conversations can be chosen at
/// once. The Direct Share path has worked this way since Phase 04 task 4 — a
/// pre-selected target lands on the confirmation rather than sending — and this
/// is that same step, reached from the list as well as from a launcher face.
///
/// Whether it was sent, false when the user closed the sheet instead.
Future<bool> showShareTargetSheet(
  BuildContext context,
  SharedPayload payload,
) async =>
    await showWeftPanel<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _ShareTargetSheet(payload: payload),
    ) ??
    false;

/// One message, written once, sent to several conversations — each its own
/// copy, so nobody sees who else got it.
///
/// The share sheet with nothing shared yet: the user ticks the chats first
/// and writes the message on the confirmation, which already sends text to
/// many chats, picks a network per merged chat and reports per chat.
///
/// [list] arrives with its people already ticked, still editable for this
/// send. Saved lists are offered above the chats either way.
Future<void> showSendToManySheet(BuildContext context, {BroadcastList? list}) {
  return showWeftPanel<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _ShareTargetSheet(
      payload: const SharedPayload(),
      compose: true,
      list: list,
    ),
  );
}

class _ShareTargetSheet extends ConsumerStatefulWidget {
  const _ShareTargetSheet({
    required this.payload,
    this.compose = false,
    this.list,
  });

  final SharedPayload payload;

  /// A saved list to start from; see [showSendToManySheet].
  final BroadcastList? list;

  /// Started from Sennit to write a message to several chats, rather than
  /// from content another app shared: the list ticks rather than picks, and
  /// the message is written on the confirmation.
  final bool compose;

  @override
  ConsumerState<_ShareTargetSheet> createState() => _ShareTargetSheetState();
}

class _ShareTargetSheetState extends ConsumerState<_ShareTargetSheet> {
  /// Null while the platform is still copying the shared files out of their
  /// grants — which is a real wait for a video, and the reason the state is
  /// nullable rather than an empty list that would read as "nothing shared".
  ResolvedShare? _resolved;

  /// The share as the ranker and the capability table need to see it.
  ///
  /// Held rather than derived per build because [ShareItem.fromSource] sniffs
  /// every file, and the list is re-ranked on each keystroke in the search
  /// field. The caption being editable does not change it: capability reads
  /// only the files, and every network carries text.
  ShareContent _content = const ShareContent();

  /// A send in flight. The list stops taking taps: two conversations chosen in
  /// quick succession would send the batch twice, and the second tap is always
  /// a mis-tap on a sheet that is about to close.
  bool _sending = false;

  /// Conversations ticked in the list. One is the ordinary case; several is a
  /// forward.
  final Set<String> _chosen = {};

  /// The confirmation step was reached from the list. Distinct from [_chosen]
  /// being non-empty, which is also true while the user is still ticking rows.
  bool _composing = false;

  /// The user asked for the list back after arriving with a target already
  /// chosen. A Direct Share row is four small faces and a mis-tap on it is
  /// ordinary; without this the only way out is to cancel the share and start
  /// again in the other app.
  bool _pickingAnother = false;

  /// What was typed in the search field, lower-cased and trimmed.
  String _query = '';

  /// Per-target outgoing network, for the merged chats where the answer is not
  /// forced. Absent means "whatever [_defaultNetworkFor] says", which is the
  /// chat's own stored send network whenever that network can carry the share.
  final Map<String, ChatNetwork> _networks = {};

  /// The saved list whose people were last ticked, named in the record of
  /// the send. Cleared with the selection.
  BroadcastList? _list;

  /// [widget.list], until the chats have arrived to tick its people in.
  late BroadcastList? _pendingList = widget.list;

  /// Files added to a message to several chats; a share brings its own.
  List<AttachmentSource> _files = const [];

  /// A message to several chats on its way, once sent.
  BroadcastRun? _run;

  late final TextEditingController _caption = TextEditingController(
    text: widget.payload.text ?? '',
  );
  final TextEditingController _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    // The send button follows the message being written.
    if (widget.compose) _caption.addListener(_captionChanged);
    if (widget.payload.uris.isEmpty) {
      _resolved = const ResolvedShare();
      _content = ShareContent(text: widget.payload.text);
    } else {
      _resolve();
    }
  }

  void _captionChanged() => setState(() {});

  @override
  void dispose() {
    _run?.dispose();
    _caption.removeListener(_captionChanged);
    _caption.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _resolve() async {
    final resolved = await ref
        .read(sharedFileResolverProvider)
        .resolveSharedFiles(widget.payload);
    if (!mounted) return;
    setState(() {
      _resolved = resolved;
      _content = ShareContent(
        text: widget.payload.text,
        items: [
          for (final source in resolved.sources) ShareItem.fromSource(source),
        ],
      );
    });
  }

  Future<void> _send(List<Chat> targets) async {
    final resolved = _resolved;
    if (_sending || resolved == null || targets.isEmpty) return;
    setState(() => _sending = true);

    // Read before the awaits below: this method outlives the sheet — it pops
    // itself at the end — so `context` is not safe to look anything up on once
    // the first send has started.
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final repository = ref.read(chatRepositoryProvider);
    final text = _caption.text.trim();
    // A forward keeps its formatting while its words are the ones it arrived
    // with; once edited, what goes is what was typed.
    final formatted = text == (widget.payload.text ?? '').trim()
        ? widget.payload.formatted
        : null;
    final problems = <String>[];
    var delivered = 0;

    for (final chat in targets) {
      // Not persisted through `setSendNetwork`: the composer's chip is a
      // standing preference for a conversation the user is *in*, and a share is
      // one gesture aimed at a conversation they may not have opened in weeks.
      // Quietly moving where their next typed message goes is not part of what
      // they asked for.
      final via = _networkFor(chat);
      final failures = <String>[];

      // Text first: a photo shared with a caption reads the wrong way round when
      // the sentence lands after the picture.
      if (text.isNotEmpty) {
        try {
          if (repository case final FormattedTextSender sender
              when formatted != null) {
            await sender.sendFormatted(chat.id, formatted, via: via);
          } else {
            await repository.send(chat.id, text, via: via);
          }
        } on Object catch (error) {
          debugPrint('weft: shared text failed to send: $error');
          failures.add(l10n.shareTextFailed);
        }
      }

      failures.addAll(
        await sendAttachments(
          l10n,
          repository,
          chat.id,
          resolved.sources,
          via: via,
        ),
      );

      final attempted = (text.isNotEmpty ? 1 : 0) + resolved.sources.length;
      // A share is the strongest signal the ranker gets: the user picked this
      // conversation out of every conversation, for this content, on purpose.
      // Only when something actually went — a share that failed entirely should
      // not promote the chat it failed to reach.
      if (attempted > failures.length) {
        delivered++;
        unawaited(ref.read(shareShortcutServiceProvider).noteSend(chat.id));
      }
      // The name is only worth carrying when there is more than one target; on
      // a single share it is already the headline of the sentence above.
      problems.addAll(
        targets.length == 1
            ? failures
            : failures.map(
                (problem) => l10n.shareProblemInChat(chat.title, problem),
              ),
      );
    }

    final headline = switch (targets.length) {
      1 => l10n.shareSentToOne(targets.single.title),
      _ when delivered == targets.length => l10n.shareSentToAll(targets.length),
      _ => l10n.shareSentToSome(delivered, targets.length),
    };
    final report = problems.isEmpty
        ? headline
        : [
            if (delivered > 0) l10n.shareReportHeadline(headline),
            ...problems,
          ].join('\n');
    messenger.showSnackBar(SnackBar(content: Text(report)));
    // Announced from here rather than through `showWeftMessage`, because the
    // sheet is about to pop and take its `ScaffoldMessenger` with it — the
    // messenger was captured above for exactly that reason. This is the only
    // report that a share went anywhere, and a share is a fire-and-forget
    // gesture: there is no screen left afterwards to check.
    if (mounted) announce(context, report);
    navigator.pop(delivered > 0);
  }

  /// Ticks [list]'s people, on the networks picked for them, adding to
  /// whatever is already ticked. Says so when some of them are not on this
  /// device any more.
  void _applyList(BroadcastList list, List<Chat> chats) {
    var missing = 0;
    var undecided = 0;
    for (final member in list.members) {
      final chat = resolveMember(member, chats);
      if (chat == null) {
        openChoices(member, chats).isEmpty ? missing++ : undecided++;
        continue;
      }
      _chosen.add(chat.id);
      if (member.network case final network?) _networks[chat.id] = network;
    }
    _list = list;
    if (missing + undecided > 0) {
      final message = [
        if (undecided > 0)
          context.l10n.broadcastListUndecidedMembers(undecided),
        if (missing > 0) context.l10n.broadcastListMissingMembers(missing),
      ].join('\n');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showWeftMessage(context, message);
      });
    }
  }

  /// "Save as list": the ticked chats, on the networks picked for them, as
  /// a new list the user names.
  Future<void> _saveAsList(List<Chat> chosen) async {
    final saved = await showBroadcastListEditor(
      context,
      members: [
        for (final chat in chosen)
          BroadcastMember.ofChat(chat, network: _networks[chat.id]),
      ],
    );
    if (saved != null && mounted) setState(() => _list = saved);
  }

  /// Adds photos or files to a message to several chats.
  Future<void> _addFiles(AttachmentPickSource source) async {
    final picked = await ref.read(attachmentPickerProvider).pick(source);
    if (picked.isEmpty || !mounted) return;
    _setFiles([..._files, ...picked]);
  }

  void _setFiles(List<AttachmentSource> files) {
    setState(() {
      _files = files;
      _content = ShareContent(
        items: [for (final source in files) ShareItem.fromSource(source)],
      );
    });
  }

  /// Sends a message written here to [targets], one by one, and stays open
  /// to show how far it got.
  ///
  /// Unlike a share, the sheet does not close on sending: a list of twenty
  /// goes out over a minute, and the user needs to see who it reached and
  /// retry who it did not. Closing the sheet does not stop it.
  void _broadcast(List<Chat> targets) {
    if (_sending || targets.isEmpty) return;
    final l10n = context.l10n;
    final repository = ref.read(chatRepositoryProvider);
    final shortcuts = ref.read(shareShortcutServiceProvider);
    final store = ref.read(broadcastListStoreProvider);
    final pace = ref.read(broadcastPauseProvider);
    final text = _caption.text.trim();
    final files = _files;
    final listName = _list?.name;
    final recordId = BroadcastListStore.newId();
    final sentAt = clock.now();

    final run = BroadcastRun(
      recipients: [
        for (final chat in targets)
          BroadcastRecipient(chat, via: _networkFor(chat)),
      ],
      parts: [
        if (text.isNotEmpty) BroadcastText(text),
        for (final file in files) BroadcastFile(file),
      ],
      pause: pace,
      send: (recipient, part) async {
        final problem = switch (part) {
          BroadcastText() => await _sendText(
            repository,
            recipient,
            part.textFor(recipient),
            l10n,
          ),
          BroadcastFile(:final source) => (await sendAttachments(
            l10n,
            repository,
            recipient.chat.id,
            [source],
            via: recipient.via,
          )).firstOrNull,
        };
        if (problem == null) unawaited(shortcuts.noteSend(recipient.chat.id));
        return problem;
      },
    );

    void record() {
      store.record(
        BroadcastRecord(
          id: recordId,
          listName: listName,
          text: text,
          files: files.length,
          sentAt: sentAt,
          deliveries: [
            for (var i = 0; i < run.recipients.length; i++)
              BroadcastDelivery(
                name: run.recipients[i].chat.title,
                room: run.recipients[i].chat.roomIds.first,
                sent: run.states[i] == BroadcastState.sent,
              ),
          ],
        ),
      );
    }

    setState(() {
      _sending = true;
      _run = run;
      _record = record;
    });
    unawaited(run.start().then((_) => _afterRound(run)));
  }

  /// Puts the message on the list of scheduled ones, for the people shown
  /// here: a list changed since does not change who gets it.
  Future<void> _sendLater(List<Chat> targets) async {
    final people = [
      for (final chat in targets)
        ?OutgoingPerson.of(chat, network: _networkFor(chat)),
    ];
    final text = _caption.text.trim();
    if (_sending || people.length != targets.length || text.isEmpty) return;
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final scheduler = ref.read(messageSchedulerProvider.notifier);
    final when = await pickScheduleTime(context, from: clock.now());
    if (when == null || !mounted) return;
    final id = 'many-${BroadcastListStore.newId()}';
    scheduler.schedule(
      ScheduledMessage.toMany(
        people,
        id: id,
        listName: _list?.name ?? '',
        body: text,
        dueAt: when,
      ),
    );
    final said = l10n.chatScheduledFor(
      DateFormat.MMMEd().addClock().format(when),
    );
    messenger.showSnackBar(SnackBar(content: Text(said)));
    announce(context, said);
    Navigator.of(context).pop();
  }

  /// Writes the record — after every round, retries included, so it always
  /// says where the message got to — and says how it went.
  ///
  /// Chained on the round rather than listened for: the sheet may be gone
  /// by the time a list of twenty has gone out, and the record must not be.
  void Function()? _record;

  void _afterRound(BroadcastRun run) {
    _record?.call();
    if (mounted) announce(context, _runHeadline(run));
  }

  void _retry(BroadcastRun run, [int? index]) =>
      unawaited(run.retry(index).then((_) => _afterRound(run)));

  static Future<String?> _sendText(
    ChatRepository repository,
    BroadcastRecipient recipient,
    String text,
    AppL10n l10n,
  ) async {
    try {
      await repository.send(recipient.chat.id, text, via: recipient.via);
      return null;
    } on Object catch (error) {
      debugPrint('weft: broadcast text failed to send: $error');
      return l10n.shareTextFailed;
    }
  }

  String _runHeadline(BroadcastRun run) {
    final l10n = context.l10n;
    final total = run.recipients.length;
    if (run.running) return l10n.broadcastProgress(run.sentCount, total);
    if (total == 1) {
      return run.sentCount == 1
          ? l10n.shareSentToOne(run.recipients.single.chat.title)
          : l10n.broadcastStateFailed;
    }
    return run.sentCount == total
        ? l10n.shareSentToAll(total)
        : l10n.shareSentToSome(run.sentCount, total);
  }

  /// The chat the share was already aimed at, or null to ask.
  ///
  /// Resolved against the chats on this device rather than trusted: the id comes
  /// from a shortcut the launcher may have been holding for weeks, and the chat
  /// behind it can have been archived, left or unmerged since. A stale target
  /// falls back to the picker, which is what a plain share does — the one thing
  /// that must not happen is sending to an id nothing on screen accounts for.
  Chat? _preselected(List<Chat> chats) {
    final id = widget.payload.targetChatId;
    if (id == null || _pickingAnother) return null;
    return chats.firstWhereOrNull((chat) => chat.id == id);
  }

  /// The networks of [chat] that can carry this share, in [Chat.networks] order.
  ///
  /// Empty only when every leg of a merged chat has refused the file, which the
  /// ranker treats as a reason to drop the target entirely — so this is empty
  /// here only for a chat the user reached past the list, through a launcher
  /// shortcut published before the file existed.
  List<ChatNetwork> _capableNetworks(Chat chat) => ref
      .read(shareTargetRankerProvider)
      .capabilities
      .capableNetworks(chat, _content);

  /// Which network this target's share rides.
  ///
  /// The user's pick if they made one and it is still a leg of the chat, else
  /// the default. Null hands the decision back to `sendSourceFor`, which is the
  /// right answer for a chat whose networks all refused the file: the send then
  /// fails with a sentence rather than being routed somewhere arbitrary.
  ChatNetwork? _networkFor(Chat chat) {
    final chosen = _networks[chat.id];
    if (chosen != null && chat.sources.any((s) => s.network == chosen)) {
      return chosen;
    }
    return _defaultNetworkFor(chat);
  }

  /// The chat's stored send network when it can carry the share, else the first
  /// leg that can.
  ///
  /// The stored network is a standing answer to "which app does this person
  /// actually read", so it wins whenever it is usable — but a 200 MB video
  /// aimed at the Signal leg of a merged chat is a send that will fail, and the
  /// WhatsApp leg beside it is the same conversation.
  ChatNetwork? _defaultNetworkFor(Chat chat) {
    final capable = _capableNetworks(chat);
    if (capable.isEmpty) return null;
    final stored = chat.sendNetwork;
    if (stored != null && capable.contains(stored)) return stored;
    return capable.first;
  }

  void _toggle(String chatId) {
    setState(() {
      if (!_chosen.remove(chatId)) _chosen.add(chatId);
    });
  }

  /// One row tapped with nothing ticked: the ordinary share, straight to the
  /// confirmation.
  void _chooseOnly(Chat chat) {
    setState(() {
      _chosen
        ..clear()
        ..add(chat.id);
      _composing = true;
    });
  }

  bool _matches(Chat chat, Map<String, KnownPhone> phones) =>
      _query.isEmpty ||
      chat.title.toLowerCase().contains(_query) ||
      phones.containsKey(chat.id);

  @override
  Widget build(BuildContext context) {
    // The whole inbox, not `visibleChatsProvider`: the rail's network filter and
    // its archived toggle describe what the user is *browsing*, and a share
    // arriving from another app has nothing to do with either. The ranker drops
    // archived and source-less chats itself, so the eligible set is the same
    // one Direct Share publishes from.
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    if (_pendingList case final list? when chats.isNotEmpty) {
      _pendingList = null;
      _applyList(list, chats);
    }
    if (_run case final run?) return _progress(run);
    final resolved = _resolved;
    final text = widget.payload.text?.trim() ?? '';
    // Nothing left to send — every shared file failed to resolve and there was
    // no text alongside them, or the files are still being read. Either way the
    // list would be a row of taps that do nothing.
    final hasContent =
        resolved != null &&
        (widget.compose || text.isNotEmpty || resolved.sources.isNotEmpty);

    // The same ranker the launcher shortcuts are published from, including this
    // run's send counts, so the four faces in Android's share sheet and the top
    // of this list are the same list twice rather than two orderings of it. No
    // cap: the shortcut surfaces have a handful of slots, this one has a scroll
    // bar and a search field.
    final ranked = ref
        .read(shareTargetRankerProvider)
        .rank(
          chats,
          now: clock.now(),
          content: _content,
          activity: ref.read(shareShortcutServiceProvider).activity,
          maxSlots: chats.length,
        );
    final byId = {for (final chat in chats) chat.id: chat};
    final targets = [for (final slot in ranked) ?byId[slot.chatId]];
    final rankedIds = {for (final chat in targets) chat.id};
    // Dropped by the capability filter — every network in the chat refused the
    // file. Shown, disabled, rather than omitted: a conversation missing from a
    // share sheet with no explanation is the failure mode the capability table
    // is written to avoid, and the user searching for it deserves the reason.
    final blocked = [
      for (final chat in chats)
        if (!chat.archived &&
            chat.sources.isNotEmpty &&
            !rankedIds.contains(chat.id))
          chat,
    ];

    final phones = ref.watch(phoneMatchesProvider(_query));
    final chosen = _chosenTargets(targets, byId);
    final preselected = chosen.isEmpty ? _preselected(targets + blocked) : null;
    final confirming = chosen.isNotEmpty ? _composing : preselected != null;
    final confirmTargets = chosen.isNotEmpty ? chosen : [?preselected];

    return WeftDraggableSheet(
      initialSize: 0.7,
      builder: (context, controller) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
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
                  _title(confirming, confirmTargets),
                  style: context.text.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                // Not over the field that holds the same words.
                if (!(confirming &&
                    !widget.compose &&
                    resolved != null &&
                    text.isNotEmpty &&
                    _content.isTextOnly)) ...[
                  const SizedBox(height: WeftSpace.xs),
                  // Live: this line says "Reading 3 files…" and then, some
                  // seconds later, what those files turned out to be. Both the
                  // wait and its end were silent, on the one screen where what is
                  // about to be sent is the only thing worth knowing.
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _summary(text, resolved),
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                if (resolved != null && resolved.sources.isNotEmpty)
                  _SharedFileStrip(sources: resolved.sources),
                // Rejections are shown here rather than after the tap: a file
                // too large to send is a fact about the share, not about the
                // conversation the user is about to choose.
                for (final problem
                    in resolved?.problems ?? const <SharedFileProblem>[])
                  Padding(
                    padding: const EdgeInsets.only(top: WeftSpace.xxs),
                    child: Text(
                      context.l10n.sharedFileProblem(problem),
                      style: context.text.labelSmall?.copyWith(
                        color: context.colors.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (confirming)
            Expanded(
              child: _ConfirmStep(
                targets: confirmTargets,
                caption: _caption,
                textOnly: _content.isTextOnly,
                enabled: hasContent && !_sending,
                canSend:
                    !widget.compose ||
                    _caption.text.trim().isNotEmpty ||
                    _files.isNotEmpty,
                networkFor: _networkFor,
                capableNetworks: _capableNetworks,
                onPickNetwork: (chat, network) =>
                    setState(() => _networks[chat.id] = network),
                onSend: () => widget.compose
                    ? _broadcast(confirmTargets)
                    : unawaited(_send(confirmTargets)),
                extras: widget.compose
                    ? _ComposeExtras(
                        caption: _caption,
                        targets: confirmTargets,
                        files: _files,
                        enabled: !_sending,
                        canAttach: ref.read(attachmentPickerProvider).supports,
                        onAdd: (source) => unawaited(_addFiles(source)),
                        onRemove: (file) => _setFiles([
                          for (final f in _files)
                            if (!identical(f, file)) f,
                        ]),
                      )
                    : null,
                onSendLater:
                    widget.compose &&
                        !kRemoteClient &&
                        _files.isEmpty &&
                        _caption.text.trim().isNotEmpty
                    ? () => unawaited(_sendLater(confirmTargets))
                    : null,
                laterHint: !widget.compose || kRemoteClient
                    ? null
                    : _files.isEmpty
                    ? context.l10n.outgoingOpenNote
                    : context.l10n.broadcastNoFilesLater,
                onChooseAnother: _sending
                    ? null
                    : () => setState(() {
                        _composing = false;
                        _pickingAnother = true;
                        // "Another" replaces when one chat was chosen and adds
                        // when several were, which is why the button says two
                        // different things. A single tap picked the wrong name
                        // and the list has to come back clean — returning to it
                        // with that name still ticked means the next tap adds a
                        // second target instead of choosing the right one. A
                        // forward built out of five ticks must not lose four of
                        // them to a sixth.
                        if (_chosen.length == 1) _chosen.clear();
                      }),
                controller: controller,
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.xl,
                0,
                WeftSpace.xl,
                WeftSpace.sm,
              ),
              child: WeftLabelledField(
                label: context.l10n.shareSearchChats,
                child: TextField(
                  controller: _search,
                  inputFormatters: const [TabMovesFocusFormatter()],
                  onChanged: (value) =>
                      setState(() => _query = value.trim().toLowerCase()),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: context.l10n.shareSearchChats,
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: context.l10n.shareClearSearch,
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
            ),
            if (widget.compose && _query.isEmpty)
              _SavedListsStrip(
                lists: ref.watch(broadcastListsProvider),
                enabled: !_sending,
                onPick: (list) => setState(() => _applyList(list, chats)),
                onManage: () => unawaited(
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const BroadcastListsScreen(),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: _TargetList(
                controller: controller,
                targets: [
                  for (final chat in targets)
                    if (_matches(chat, phones)) chat,
                ],
                blocked: [
                  for (final chat in blocked)
                    if (_matches(chat, phones)) chat,
                ],
                chosen: _chosen,
                enabled: hasContent && !_sending,
                query: _query,
                phones: phones,
                onTap: (chat) => _chosen.isEmpty && !widget.compose
                    ? _chooseOnly(chat)
                    : _toggle(chat.id),
                onToggle: (chat) => _toggle(chat.id),
              ),
            ),
            if (_chosen.isNotEmpty)
              _MultiSelectBar(
                count: _chosen.length,
                enabled: hasContent && !_sending,
                onClear: () => setState(() {
                  _chosen.clear();
                  _list = null;
                }),
                onContinue: () => setState(() => _composing = true),
                onSaveAsList: widget.compose
                    ? () => unawaited(_saveAsList(chosen))
                    : null,
              ),
          ],
        ],
      ),
    );
  }

  /// The sheet once a message to several chats is on its way.
  Widget _progress(BroadcastRun run) {
    return WeftDraggableSheet(
      initialSize: 0.7,
      builder: (context, controller) => ListenableBuilder(
        listenable: run,
        builder: (context, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: WeftSpace.xl,
                vertical: WeftSpace.sm,
              ),
              child: Semantics(
                liveRegion: !run.running,
                child: Text(
                  _runHeadline(run),
                  style: context.text.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            if (run.running)
              LinearProgressIndicator(
                value: run.recipients.isEmpty
                    ? null
                    : run.states
                              .where((s) => s != BroadcastState.waiting)
                              .length /
                          run.recipients.length,
              ),
            Expanded(
              child: _BroadcastProgress(
                run: run,
                controller: controller,
                onRetry: (index) => _retry(run, index),
                onOpen: (chat) => openBroadcastChat(context, chat.id),
              ),
            ),
            _ProgressBar(
              failed: run.failedCount,
              running: run.running,
              onRetryFailed: () => _retry(run),
              onDone: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }

  /// The ticked chats, in ranked order.
  ///
  /// Anything ticked that has since fallen out of the ranking — a chat archived
  /// while the sheet was open — keeps its place at the end rather than
  /// disappearing from a confirmation the user is looking at.
  List<Chat> _chosenTargets(List<Chat> ranked, Map<String, Chat> byId) {
    if (_chosen.isEmpty) return const [];
    final order = {for (var i = 0; i < ranked.length; i++) ranked[i].id: i};
    return [for (final id in _chosen) byId[id]].nonNulls.toList()..sort(
      (a, b) => (order[a.id] ?? ranked.length).compareTo(
        order[b.id] ?? ranked.length,
      ),
    );
  }

  String _title(bool confirming, List<Chat> targets) {
    final l10n = context.l10n;
    if (!confirming) {
      return widget.compose ? l10n.sendToManyTitle : l10n.shareTitle;
    }
    return targets.length == 1
        ? l10n.shareSendToOne(targets.single.title)
        : l10n.shareSendToMany(targets.length);
  }

  /// What is about to be sent, in one line.
  String _summary(String text, ResolvedShare? resolved) {
    final l10n = context.l10n;
    if (widget.compose) return l10n.sendToManyHint;
    if (resolved == null) {
      return l10n.shareReadingFiles(widget.payload.uris.length);
    }

    final files = resolved.sources;
    final bytes = files.fold(0, (sum, source) => sum + source.sizeBytes);
    final fileSummary = switch (files.length) {
      0 => null,
      1 => '${files.single.basename} · ${l10n.fileSize(bytes)}',
      _ =>
        '${l10n.shareFileCount(files.length)} · '
            '${l10n.fileSize(bytes)}',
    };

    if (text.isEmpty) return fileSummary ?? l10n.shareNothingToSend;
    final quoted = l10n.shareQuotedText(_preview(text));
    return fileSummary == null ? quoted : '$quoted · $fileSummary';
  }

  static String _preview(String text) =>
      text.length > 120 ? '${text.substring(0, 120)}…' : text;
}

/// The conversations, ranked, with the ones that cannot take this share below.
class _TargetList extends ConsumerWidget {
  const _TargetList({
    required this.controller,
    required this.targets,
    required this.blocked,
    required this.chosen,
    required this.enabled,
    required this.query,
    required this.phones,
    required this.onTap,
    required this.onToggle,
  });

  final ScrollController controller;

  /// Ranked and capable, in the order [ShareTargetRanker] put them.
  final List<Chat> targets;

  /// Filtered out by the capability table — drawn, disabled, with the reason.
  final List<Chat> blocked;

  final Set<String> chosen;
  final bool enabled;
  final String query;

  /// The chats [query] is a phone number of, with that number.
  final Map<String, KnownPhone> phones;
  final ValueChanged<Chat> onTap;
  final ValueChanged<Chat> onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (targets.isEmpty && blocked.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(WeftSpace.xl),
          child: Text(
            query.isEmpty
                ? context.l10n.shareNoChats
                : context.l10n.shareNoMatches,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final headers = blocked.isEmpty ? 0 : 1;
    return ListView.builder(
      controller: controller,
      itemCount: targets.length + headers + blocked.length,
      itemBuilder: (context, i) {
        if (i < targets.length) {
          final chat = targets[i];
          return _TargetTile(
            chat: chat,
            enabled: enabled,
            selected: chosen.contains(chat.id),
            selecting: chosen.isNotEmpty,
            phoneNote: phoneMatchNote(
              context.l10n,
              phones[chat.id],
              chat.title,
            ),
            onTap: () => onTap(chat),
            onToggle: () => onToggle(chat),
          );
        }
        if (i == targets.length) {
          return Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.xl,
              WeftSpace.md,
              WeftSpace.xl,
              WeftSpace.xs,
            ),
            child: Semantics(
              header: true,
              child: Text(
                context.l10n.shareCannotCarry,
                style: context.text.labelMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
          );
        }
        return _TargetTile(
          chat: blocked[i - targets.length - headers],
          enabled: false,
          selected: false,
          selecting: false,
          reason: context.l10n.shareTargetNoNetworkForFile,
          onTap: () {},
          onToggle: () {},
        );
      },
    );
  }
}

/// One conversation as a share target.
///
/// The avatar is the inbox's own [WeftAvatar], picture and all: a share sheet
/// that draws initials where the app draws faces reads as a different app's
/// list of the same people.
class _TargetTile extends ConsumerWidget {
  const _TargetTile({
    required this.chat,
    required this.enabled,
    required this.selected,
    required this.selecting,
    required this.onTap,
    required this.onToggle,
    this.reason,
    this.phoneNote,
  });

  final Chat chat;
  final bool enabled;
  final bool selected;

  /// At least one row is ticked, so a tap toggles rather than confirms.
  final bool selecting;

  /// Why this row cannot be chosen, when it cannot.
  final String? reason;

  /// The number this row was found by, in place of its last activity.
  final String? phoneNote;

  final VoidCallback onTap;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subtitle = reason ?? phoneNote ?? _lastActivity(chat);
    // One node for the row. A tile with an `onTap` *and* a `Checkbox` presents
    // a reader with two adjacent targets doing different things — open, and
    // add to the selection — neither of which said which chat it belonged to.
    // The blocked rows matter more: `enabled: false` lets a reader skip the
    // tile outright, so the reason it cannot take this share, which is the only
    // useful thing on it, never arrives.
    return Semantics(
      container: true,
      enabled: enabled,
      checked: reason != null ? null : selected,
      label: semanticsSentence([
        chat.title,
        chat.networks.isEmpty ? null : context.l10n.networkNames(chat.networks),
        reason == null ? null : context.l10n.shareTargetBlocked(reason!),
        reason != null ? null : subtitle,
      ]),
      excludeSemantics: true,
      // Restated: excluding the subtree excludes the tile's own actions with
      // it, and the long-press is how multi-select is entered at all.
      onTap: enabled ? onTap : null,
      onLongPress: enabled && !selecting ? onToggle : null,
      child: _tile(context, ref, subtitle),
    );
  }

  Widget _tile(BuildContext context, WidgetRef ref, String? subtitle) {
    return ListTile(
      enabled: enabled,
      selected: selected,
      leading: WeftAvatar(
        label: chat.title,
        imageUrl: chat.avatarUrl,
        imageHeaders: ref.watch(mediaHeadersProvider),
        networks: chat.networks,
        bridge: chat.soleBridge,
        size: 40,
      ),
      title: Text(chat.title),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: reason == null
                  ? null
                  : context.text.bodySmall?.copyWith(
                      color: context.colors.error,
                    ),
            ),
      // A checkbox rather than a long-press alone: forwarding to several people
      // is the reason the multi-select exists, and a gesture nothing on screen
      // mentions is a feature only its author finds.
      trailing: reason != null
          ? null
          // Kept reachable as its own node under the row's group label: adding
          // a target and opening one are different acts, and a reader needs
          // both. It is the *unlabelled* pair of them that was the bug.
          : NamedButton(
              label: selected
                  ? context.l10n.shareRemoveTarget(chat.title)
                  : context.l10n.shareAddTarget(chat.title),
              onPressed: enabled ? onToggle : null,
              child: Checkbox(
                value: selected,
                onChanged: enabled ? (_) => onToggle() : null,
              ),
            ),
      onTap: enabled ? onTap : null,
      onLongPress: enabled && !selecting ? onToggle : null,
    );
  }

  static String? _lastActivity(Chat chat) {
    final at = chat.lastActivityAt;
    return at == null ? null : DateFormat.yMMMd().format(at);
  }
}

/// "3 selected", and the way on.
class _MultiSelectBar extends StatelessWidget {
  const _MultiSelectBar({
    required this.count,
    required this.enabled,
    required this.onClear,
    required this.onContinue,
    this.onSaveAsList,
  });

  final int count;
  final bool enabled;
  final VoidCallback onClear;
  final VoidCallback onContinue;

  /// Keeps the ticked chats as a broadcast list; null where that makes no
  /// sense — a share from another app.
  final VoidCallback? onSaveAsList;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.sm,
        WeftSpace.lg,
        WeftSpace.md,
      ),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.palette.border)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: Text(
                context.l10n.shareChatsSelected(count),
                style: context.text.labelLarge,
              ),
            ),
            if (onSaveAsList != null)
              IconButton(
                tooltip: context.l10n.broadcastListSaveAs,
                icon: const Icon(Icons.bookmark_add_outlined),
                onPressed: enabled ? onSaveAsList : null,
              ),
            TextButton(
              onPressed: onClear,
              child: Text(context.l10n.commonClear),
            ),
            const SizedBox(width: WeftSpace.sm),
            FilledButton(
              onPressed: enabled ? onContinue : null,
              child: Text(context.l10n.commonContinue),
            ),
          ],
        ),
      ),
    );
  }
}

/// The last step: what is going, where it is going, and on which network.
///
/// Reached two ways and identical in both — from the list, and straight away
/// when the intent already carried a `targetChatId` (an Android Direct Share
/// face, or the iOS extension's own picker). The user has already answered
/// "who" in that case, so asking again is the sheet arguing with the choice they
/// just made in another app.
///
/// It is still a confirmation and not an immediate send. The strip above shows
/// *what* is about to go, which is the half a share sheet's four small faces
/// cannot show, and a share is unrecallable in a way that earns one tap.
class _ConfirmStep extends StatelessWidget {
  const _ConfirmStep({
    required this.targets,
    required this.caption,
    required this.textOnly,
    required this.enabled,
    this.canSend = true,
    required this.networkFor,
    required this.capableNetworks,
    required this.onPickNetwork,
    required this.onSend,
    required this.onChooseAnother,
    required this.controller,
    this.extras,
    this.onSendLater,
    this.laterHint,
  });

  /// Schedules it instead; null where there is nothing to schedule.
  final VoidCallback? onSendLater;

  /// What to know about sending later; null where that is not offered.
  final String? laterHint;

  /// What a message to several chats adds under the field: files, the
  /// first-name placeholder, a preview, a warning for a long list.
  final Widget? extras;

  final List<Chat> targets;
  final TextEditingController caption;

  /// Nothing but text is being shared, so the field below is the message rather
  /// than a caption on a picture.
  final bool textOnly;

  /// False while the files are still being read, and after the send has begun.
  final bool enabled;

  /// False while there is nothing to send yet: a message to several chats
  /// that has not been written.
  final bool canSend;

  final ChatNetwork? Function(Chat chat) networkFor;
  final List<ChatNetwork> Function(Chat chat) capableNetworks;
  final void Function(Chat chat, ChatNetwork network) onPickNetwork;

  final VoidCallback onSend;

  /// Null once a send is in flight — there is no longer another chat to choose.
  final VoidCallback? onChooseAnother;

  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: controller,
            // The field's label stands on its upper edge.
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.xl,
              WeftSpace.sm,
              WeftSpace.xl,
              0,
            ),
            children: [
              TextField(
                controller: caption,
                textCapitalization: TextCapitalization.sentences,
                inputFormatters: const [TabMovesFocusFormatter()],
                enabled: enabled,
                // A message to several chats is written here, so start here.
                autofocus: !canSend,
                minLines: 1,
                // Text is what is being sent, so as much of it as fits is seen
                // before it goes; a caption stays small under its picture.
                maxLines: textOnly ? 12 : 4,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: textOnly
                      ? context.l10n.chatComposerMessage
                      : context.l10n.shareCaptionField,
                  hintText: textOnly
                      ? context.l10n.chatComposerMessage
                      : context.l10n.shareCaptionHint,
                ),
              ),
              ?extras,
              const SizedBox(height: WeftSpace.sm),
              for (final chat in targets)
                _ConfirmTargetTile(
                  chat: chat,
                  network: networkFor(chat),
                  capable: capableNetworks(chat),
                  onPickNetwork: (network) => onPickNetwork(chat, network),
                ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsetsDirectional.fromSTEB(
            WeftSpace.lg,
            WeftSpace.sm,
            WeftSpace.lg,
            WeftSpace.md,
          ),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: context.palette.border)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: enabled && canSend ? onSend : null,
                    icon: const Icon(Icons.send),
                    label: Text(
                      targets.length == 1
                          ? context.l10n.shareSendToOne(targets.single.title)
                          : context.l10n.shareSendToMany(targets.length),
                    ),
                  ),
                ),
                if (laterHint case final hint?) ...[
                  const SizedBox(height: WeftSpace.xs),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      key: const ValueKey('broadcast-send-later'),
                      onPressed: enabled ? onSendLater : null,
                      icon: const Icon(Icons.schedule_send_rounded),
                      label: Text(context.l10n.scheduledMessagesHeader),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: WeftSpace.xs),
                    child: Text(
                      hint,
                      textAlign: TextAlign.center,
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
                TextButton(
                  onPressed: onChooseAnother,
                  child: Text(
                    targets.length == 1
                        ? context.l10n.shareChooseAnother
                        : context.l10n.shareChangeSelection,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// One chosen conversation, and the network its copy of the share rides.
class _ConfirmTargetTile extends ConsumerWidget {
  const _ConfirmTargetTile({
    required this.chat,
    required this.network,
    required this.capable,
    required this.onPickNetwork,
  });

  final Chat chat;

  /// Resolved answer for this target, or null when nothing here can carry it.
  final ChatNetwork? network;

  /// The legs of [chat] that can take this share. One is not a choice; none is
  /// a problem worth saying out loud.
  final List<ChatNetwork> capable;

  final ValueChanged<ChatNetwork> onPickNetwork;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: WeftAvatar(
        label: chat.title,
        imageUrl: chat.avatarUrl,
        imageHeaders: ref.watch(mediaHeadersProvider),
        networks: chat.networks,
        bridge: chat.soleBridge,
        size: 40,
      ),
      title: Text(chat.title),
      subtitle: Text(
        switch (network) {
          null => context.l10n.shareTargetNoNetworkForFile,
          final n => context.l10n.attachmentPreviewVia(n.label),
        },
        style: network == null
            ? context.text.bodySmall?.copyWith(color: context.colors.error)
            : null,
      ),
      // The composer's own chip, narrowed to the legs that can carry this
      // share: offering Signal for a 200 MB video is offering a send that
      // fails, and the WhatsApp leg beside it is the same conversation.
      trailing: capable.length > 1 && network != null
          ? SendNetworkChip(
              chat: chat,
              current: network!,
              networks: capable,
              onPick: onPickNetwork,
            )
          : null,
    );
  }
}

/// The shared files, as pictures rather than as a count.
///
/// A share sheet is opened from another app, so the user has already lost sight
/// of what they picked; "3 files" is not enough to catch having shared the wrong
/// screenshot. The tiles are the composer's own — [AttachmentSourceThumbnail] —
/// so a photo looks the same on the way in as it does on the way out, and the
/// name under each is what a tooltip cannot be on a touchscreen.
///
/// Deliberately *not* `AttachmentBubble`, despite the phase asking for it: that
/// widget dispatches on `WeftMessage.kind` and fetches its pixels through
/// `ChatRepository.attachmentBytes(roomId, eventId)`. A staged share has no
/// event, no room and no bytes on the homeserver, so every photo would draw the
/// broken-attachment placeholder — and reaching it at all would mean inventing
/// a `WeftMessage` with a fabricated event id. The rule behind the instruction
/// is "no second preview implementation", and this is the first one: the same
/// tile the attachment preview sheet shows before a send from the composer.
class _SharedFileStrip extends StatelessWidget {
  const _SharedFileStrip({required this.sources});

  final List<AttachmentSource> sources;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: WeftSpace.sm),
      child: SizedBox(
        // Scaled with the caption under each thumbnail. At 2.0x the label alone
        // is around 24dp, and a fixed 88 put the name through the bottom of the
        // strip.
        height: 64 + WeftSpace.xxs + MediaQuery.textScalerOf(context).scale(16),
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: sources.length,
          separatorBuilder: (_, _) => const SizedBox(width: WeftSpace.xs),
          itemBuilder: (context, i) {
            final source = sources[i];
            return SizedBox(
              width: 64,
              // One node per file: a thumbnail with no label and a name beneath
              // it were two nodes, and only one of them said anything.
              child: MergeSemantics(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AttachmentSourceThumbnail(
                      source: source,
                      // The same sniff the plan will run, so the icon here and the
                      // bubble that follows cannot disagree about what this is.
                      kind: messageKindFor(sniffMimeType(source)),
                      size: 64,
                    ),
                    const SizedBox(height: WeftSpace.xxs),
                    Text(
                      source.basename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: context.text.labelSmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The saved lists, above the chats: a tap ticks a list's people.
class _SavedListsStrip extends StatelessWidget {
  const _SavedListsStrip({
    required this.lists,
    required this.enabled,
    required this.onPick,
    required this.onManage,
  });

  final List<BroadcastList> lists;
  final bool enabled;
  final ValueChanged<BroadcastList> onPick;
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.xl),
        children: [
          for (final list in lists)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: WeftSpace.xs),
              child: ActionChip(
                avatar: BroadcastListBadge(list: list, size: 24),
                label: Text(list.name),
                tooltip: l10n.broadcastListMemberCount(list.members.length),
                onPressed: enabled && list.members.isNotEmpty
                    ? () => onPick(list)
                    : null,
              ),
            ),
          ActionChip(
            avatar: Icon(
              lists.isEmpty ? Icons.add_rounded : Icons.tune_rounded,
              size: 18,
            ),
            label: Text(
              lists.isEmpty ? l10n.broadcastListNew : l10n.broadcastListsManage,
            ),
            onPressed: onManage,
          ),
        ],
      ),
    );
  }
}

/// Under the message to several chats: files, `{name}`, a preview of how it
/// reads, and a word about long lists.
class _ComposeExtras extends StatelessWidget {
  const _ComposeExtras({
    required this.caption,
    required this.targets,
    required this.files,
    required this.enabled,
    required this.canAttach,
    required this.onAdd,
    required this.onRemove,
  });

  final TextEditingController caption;
  final List<Chat> targets;
  final List<AttachmentSource> files;
  final bool enabled;
  final bool Function(AttachmentPickSource source) canAttach;
  final ValueChanged<AttachmentPickSource> onAdd;
  final ValueChanged<AttachmentSource> onRemove;

  /// Puts `{name}` where the cursor is, or at the end.
  void _insertName() {
    final value = caption.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    caption.value = TextEditingValue(
      text: value.text.replaceRange(
        selection.start,
        selection.end,
        kBroadcastNameToken,
      ),
      selection: TextSelection.collapsed(
        offset: selection.start + kBroadcastNameToken.length,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = caption.text.trim();
    final personal = text.contains(kBroadcastNameToken);
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: WeftSpace.xs),
        Wrap(
          spacing: WeftSpace.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActionChip(
              avatar: const Icon(Icons.badge_outlined, size: 18),
              label: Text(l10n.broadcastInsertName),
              tooltip: l10n.broadcastNameHelp(kBroadcastNameToken),
              onPressed: enabled ? _insertName : null,
            ),
            if (canAttach(AttachmentPickSource.media))
              IconButton(
                tooltip: l10n.attachSourceMedia,
                icon: const Icon(Icons.photo_library_outlined),
                onPressed: enabled
                    ? () => onAdd(AttachmentPickSource.media)
                    : null,
              ),
            if (canAttach(AttachmentPickSource.files))
              IconButton(
                tooltip: l10n.attachSourceFiles,
                icon: const Icon(Icons.attach_file_rounded),
                onPressed: enabled
                    ? () => onAdd(AttachmentPickSource.files)
                    : null,
              ),
          ],
        ),
        if (files.isNotEmpty)
          Wrap(
            spacing: WeftSpace.xs,
            runSpacing: WeftSpace.xs,
            children: [
              for (final file in files)
                InputChip(
                  avatar: const Icon(
                    Icons.insert_drive_file_outlined,
                    size: 18,
                  ),
                  label: Text(file.basename, overflow: TextOverflow.ellipsis),
                  deleteButtonTooltipMessage: l10n.attachmentPreviewRemove(
                    file.basename,
                  ),
                  onDeleted: enabled ? () => onRemove(file) : null,
                ),
            ],
          ),
        if (personal && targets.isNotEmpty) ...[
          const SizedBox(height: WeftSpace.sm),
          Text(l10n.broadcastPreviewTitle, style: context.text.labelMedium),
          for (final chat in targets.take(2))
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: WeftSpace.xs),
              padding: const EdgeInsets.all(WeftSpace.sm),
              decoration: BoxDecoration(
                color: context.colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(WeftSpace.sm),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    chat.title,
                    style: context.text.labelSmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                  Text(personalise(text, chat.title)),
                ],
              ),
            ),
        ],
        if (targets.length > kBroadcastWarnAbove)
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: context.colors.onSurfaceVariant,
                ),
                const SizedBox(width: WeftSpace.xs),
                Expanded(
                  child: Text(
                    l10n.broadcastWarnMany(targets.length),
                    style: muted,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Who a message to several chats has reached so far, each a tap from their
/// chat, and a retry beside those it has not.
class _BroadcastProgress extends ConsumerWidget {
  const _BroadcastProgress({
    required this.run,
    required this.controller,
    required this.onRetry,
    required this.onOpen,
  });

  final BroadcastRun run;
  final ScrollController controller;
  final ValueChanged<int> onRetry;
  final ValueChanged<Chat> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final headers = ref.watch(mediaHeadersProvider);
    return ListView.builder(
      controller: controller,
      itemCount: run.recipients.length,
      itemBuilder: (context, i) {
        final chat = run.recipients[i].chat;
        final state = run.states[i];
        final failed = state == BroadcastState.failed;
        final status = switch (state) {
          BroadcastState.waiting => l10n.broadcastStateWaiting,
          BroadcastState.sending => l10n.broadcastStateSending,
          BroadcastState.sent => l10n.broadcastStateSent,
          BroadcastState.failed => [
            l10n.broadcastStateFailed,
            ...run.problems[i],
          ].join(' · '),
        };
        return ListTile(
          leading: WeftAvatar(
            label: chat.title,
            imageUrl: chat.avatarUrl,
            imageHeaders: headers,
            networks: chat.networks,
            bridge: chat.soleBridge,
            size: 40,
          ),
          title: Text(chat.title),
          subtitle: Text(
            status,
            style: failed
                ? context.text.bodySmall?.copyWith(color: context.colors.error)
                : null,
          ),
          trailing: switch (state) {
            BroadcastState.sending => const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            BroadcastState.sent => Icon(
              Icons.check_circle_rounded,
              color: context.colors.primary,
            ),
            BroadcastState.failed => IconButton(
              tooltip: l10n.broadcastRetryOne(chat.title),
              icon: const Icon(Icons.refresh_rounded),
              onPressed: run.running ? null : () => onRetry(i),
            ),
            BroadcastState.waiting => null,
          },
          onTap: () => onOpen(chat),
        );
      },
    );
  }
}

/// "Retry failed" and "Done".
class _ProgressBar extends StatelessWidget {
  const _ProgressBar({
    required this.failed,
    required this.running,
    required this.onRetryFailed,
    required this.onDone,
  });

  final int failed;
  final bool running;
  final VoidCallback onRetryFailed;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.sm,
        WeftSpace.lg,
        WeftSpace.md,
      ),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.palette.border)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            if (failed > 0 && !running)
              TextButton.icon(
                icon: const Icon(Icons.refresh_rounded),
                label: Text(l10n.broadcastRetryFailed(failed)),
                onPressed: onRetryFailed,
              ),
            const Spacer(),
            FilledButton(
              onPressed: onDone,
              // Closing while it runs does not stop it; the record says
              // where it got to.
              child: Text(running ? l10n.commonHide : l10n.commonDone),
            ),
          ],
        ),
      ),
    );
  }
}
