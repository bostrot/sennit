import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/a11y.dart' show showWeftMessage;
import '../../app/attention_providers.dart';
import '../../app/contact_greetings_question.dart';
import '../../app/device_unlock_providers.dart';
import '../../app/first_start.dart';
import '../../app/first_steps.dart';
import '../../app/localisation.dart';
import '../../app/settings_paths.dart';
import '../../app/lost_sign_in_providers.dart';
import '../../app/occasion_providers.dart';
import '../../app/providers.dart';
import '../../app/review_providers.dart';
import '../../app/session_providers.dart';
import '../../app/stores.dart';
import '../../app/sync_providers.dart';
import '../../app/usage_stats_providers.dart';
import '../../services/bridges/lost_sign_ins.dart';
import '../../services/contacts/device_contacts.dart';
import '../../services/tips/attention.dart';
import 'archive_note.dart';
import 'first_steps.dart';
import 'inbox_note.dart';
import 'inbox_shortcut_bar.dart';
import 'name_merges_note.dart';
import 'separated_note.dart';
import 'waiting_separation_note.dart';
import 'sign_in_note.dart';

/// What the chat list has to say, one at a time: a messenger that is signed out
/// or about to be, chats that left a contact again, contacts merged by name
/// alone, another device that still has to hand over the keys,
/// settings the other devices share, chats that moved to the archive, the first
/// steps after connecting a messenger, birthdays out of the address book that
/// would be greeted automatically. Those do not wait, and hold back the
/// rest. After them whatever [attentionProvider] says it is the turn of:
/// the names out of the phone's address book, the other designs, a tip, the
/// star on GitHub.
///
/// It also tells that queue when the chat list has been in front, untouched,
/// for a moment; see [Attention.look].
class InboxNotes extends ConsumerStatefulWidget {
  const InboxNotes({
    super.key,
    required this.onSignIn,
    this.openerOf,
    this.chatBeside = false,
  });

  /// Opens the sign-in of a messenger that is signed out.
  final void Function(LostSignIn loss) onSignIn;

  /// What opens a messenger's own app, null where this device cannot.
  final OpenNetworkApp? Function(ChatNetwork network)? openerOf;

  /// Whether the open chat shows next to the list, rather than over it.
  final bool chatBeside;

  /// How long the chat list is at rest before anything asks for attention.
  static const Duration rest = Duration(seconds: 3);

  /// When to look again after somebody was writing.
  static const Duration _whileTyping = Duration(seconds: 30);

  @override
  ConsumerState<InboxNotes> createState() => _InboxNotesState();
}

class _InboxNotesState extends ConsumerState<InboxNotes>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _inFront = false;

  /// Whether the user has come back to the chats, rather than just started.
  bool _returned = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  /// Nothing over the chat list, and its tab is the one that shows.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inFront =
        (ModalRoute.isCurrentOf(context) ?? true) &&
        TickerMode.valuesOf(context).enabled;
    if (inFront == _inFront) return;
    _inFront = inFront;
    if (inFront) {
      _wait(InboxNotes.rest);
    } else {
      _returned = true;
      _timer?.cancel();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_inFront) _wait(InboxNotes.rest);
      return;
    }
    _timer?.cancel();
    // A computer's chat list never goes away; its window does.
    if (state == AppLifecycleState.hidden && context.isDesktop) {
      _returned = true;
    }
  }

  void _wait(Duration time) {
    _timer?.cancel();
    _timer = Timer(time, _look);
  }

  void _look() {
    if (!mounted || !_inFront) return;
    // A chat was opened in this very moment, and no frame has shown it yet.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final typing = _typing;
    final next = ref
        .read(attentionProvider.notifier)
        .look(
          returned: _returned,
          typing: typing,
          chatBeside: widget.chatBeside,
        );
    if (typing) _wait(InboxNotes._whileTyping);
    switch (next) {
      case AttentionKind.statistics:
        unawaited(ref.read(attentionPartsProvider)?.askStatistics(context));
      case AttentionKind.rating:
        unawaited(ref.read(reviewPrompterProvider)?.ask());
      default:
        break;
    }
  }

  /// Something is half written, in whatever field has the focus: on a computer
  /// the message is beside the chat list.
  static bool get _typing =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>()
          ?.controller
          .text
          .trim()
          .isNotEmpty ??
      false;

  @override
  Widget build(BuildContext context) {
    // The chat beside the list was closed: that is a quiet moment too.
    ref.listen(selectedChatProvider, (_, chat) {
      if (chat == null && widget.chatBeside && _inFront) _wait(InboxNotes.rest);
    });
    if (ref.watch(signInNoteProvider) != null) {
      return SignInNote(onSignIn: widget.onSignIn, openerOf: widget.openerOf);
    }
    if (ref.watch(separatedChatsProvider).isNotEmpty) {
      return const SeparatedNote();
    }
    if (ref.watch(waitingNoteProvider) != null) {
      return const WaitingSeparationNote();
    }
    if (ref.watch(nameMergesNoteProvider)) return const NameMergesNote();
    if (ref.watch(unlockNoteProvider)) return const UnlockWaitingNote();
    if (ref.watch(settingsOfferProvider)) return const SettingsOfferNote();
    if (ref.watch(archiveNoteCountProvider) > 0) return const ArchiveNote();
    if (ref.watch(firstStepsProvider) != null) return const FirstStepsNote();
    if (ref.watch(contactGreetingsToAskProvider).isNotEmpty) {
      return const ContactGreetingsQuestion();
    }
    final card = ref.watch(attentionProvider);
    return switch (card?.kind) {
      AttentionKind.contacts => const ContactsNote(),
      AttentionKind.design => const DesignNote(),
      AttentionKind.star || AttentionKind.tip =>
        ref.watch(attentionPartsProvider)?.card(card!) ??
            const SizedBox.shrink(),
      _ => const SizedBox.shrink(),
    };
  }
}

/// Networks that know people by their phone number.
const Set<ChatNetwork> _byPhoneNumber = {
  ChatNetwork.whatsapp,
  ChatNetwork.signal,
  ChatNetwork.telegram,
  ChatNetwork.gmessages,
  ChatNetwork.imessage,
};

/// Whether to offer the names out of the address book: after a first start on
/// a phone, once there is a chat they could name.
final contactsNoteProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null ||
      kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.iOS) ||
      !settings.getBool(WeftSettings.contactsOffered) ||
      settings.getBool(WeftSettings.useDeviceContactNames)) {
    return false;
  }
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  return chats.any((chat) => chat.networks.any(_byPhoneNumber.contains));
});

/// Whether to say that there are other designs: once, to somebody who was here
/// before them and has never chosen one.
final designNoteProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  if (kDemoMode) return false;
  final settings = storesOrNull(ref)?.settings;
  return settings != null &&
      !FirstStart(settings).open &&
      settings.getString(WeftSettings.design) == null &&
      settings.getString(WeftSettings.designDefault) == null &&
      !settings.getBool(WeftSettings.designNoteClosed);
});

/// Says what older messages and settings are waiting for.
class UnlockWaitingNote extends ConsumerWidget {
  const UnlockWaitingNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => InboxNote(
    icon: Icons.hourglass_empty_rounded,
    title: context.l10n.unlockWaitingTitle,
    body: context.l10n.unlockWaitingBody,
    onClose: ref.read(unlockNoteProvider.notifier).close,
  );
}

/// Asks, once, whether the settings the account's other devices share should
/// come to this one too. Nothing is switched on without the tap.
class SettingsOfferNote extends ConsumerWidget {
  const SettingsOfferNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    void answer(String key) {
      ref.read(storesProvider).settings.setBool(key, value: true);
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return InboxNote(
      icon: Icons.sync_rounded,
      title: l10n.deviceSyncOfferTitle,
      body: l10n.deviceSyncOfferBody,
      action: l10n.deviceSyncOfferAction,
      onAction: () {
        answer(WeftSettings.syncEnabled);
        ref.read(usageStatsProvider).deviceSyncOn();
        showWeftMessage(
          context,
          l10n.deviceSyncOfferDone(SettingsPaths.deviceSync(l10n)),
        );
      },
      onClose: () => answer(WeftSettings.syncOfferClosed),
    );
  }
}

class DesignNote extends ConsumerWidget {
  const DesignNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    void close() {
      ref
          .read(storesProvider)
          .settings
          .setBool(WeftSettings.designNoteClosed, value: true);
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return InboxNote(
      icon: Icons.palette_outlined,
      title: l10n.designNoteTitle,
      body: l10n.designNoteBody,
      action: l10n.designNoteAction,
      onAction: () {
        close();
        openAppearance(context);
      },
      onClose: close,
    );
  }
}

class ContactsNote extends ConsumerStatefulWidget {
  const ContactsNote({super.key});

  @override
  ConsumerState<ContactsNote> createState() => _ContactsNoteState();
}

class _ContactsNoteState extends ConsumerState<ContactsNote> {
  bool _busy = false;

  void _close() {
    ref.read(storesProvider).settings.remove(WeftSettings.contactsOffered);
    ref.read(settingsRevisionProvider.notifier).bump();
  }

  /// Any answer to the system's question settles it; the switch stays in
  /// Settings.
  Future<void> _use() async {
    setState(() => _busy = true);
    final revision = ref.read(settingsRevisionProvider.notifier);
    final settings = ref.read(storesProvider).settings;
    try {
      await enableDeviceContacts(settings, onChanged: revision.bump);
    } on Object catch (error) {
      debugPrint('weft: could not read the address book: $error');
    }
    if (mounted) _close();
  }

  @override
  Widget build(BuildContext context) => InboxNote(
    icon: Icons.contacts_outlined,
    title: context.l10n.contactsNoteTitle,
    body: context.l10n.setupContactsBody,
    action: context.l10n.setupContactsAction,
    onAction: _busy ? null : () => unawaited(_use()),
    onClose: _close,
  );
}
