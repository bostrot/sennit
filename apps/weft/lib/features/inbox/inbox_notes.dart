import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/a11y.dart' show showWeftMessage;
import '../../app/device_unlock_providers.dart';
import '../../app/first_start.dart';
import '../../app/first_steps.dart';
import '../../app/localisation.dart';
import '../../app/lost_sign_in_providers.dart';
import '../../app/providers.dart';
import '../../app/session_providers.dart';
import '../../app/stores.dart';
import '../../app/sync_providers.dart';
import '../../app/usage_stats_providers.dart';
import '../../services/bridges/lost_sign_ins.dart';
import '../../services/contacts/device_contacts.dart';
import 'archive_note.dart';
import 'first_steps.dart';
import 'inbox_note.dart';
import 'inbox_shortcut_bar.dart';
import 'sign_in_note.dart';

/// What the chat list has to say, one at a time: a messenger that is signed out
/// or about to be, another device that still has to hand over the keys, and
/// once each, settings the other devices share, chats that moved to the
/// archive, the first steps, the names out of the phone's address book, the
/// other designs.
class InboxNotes extends ConsumerWidget {
  const InboxNotes({super.key, required this.onSignIn, this.openerOf});

  /// Opens the sign-in of a messenger that is signed out.
  final void Function(LostSignIn loss) onSignIn;

  /// What opens a messenger's own app, null where this device cannot.
  final OpenNetworkApp? Function(ChatNetwork network)? openerOf;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(signInNoteProvider) != null) {
      return SignInNote(onSignIn: onSignIn, openerOf: openerOf);
    }
    if (ref.watch(unlockNoteProvider)) return const UnlockWaitingNote();
    if (ref.watch(settingsOfferProvider)) return const SettingsOfferNote();
    if (ref.watch(archiveNoteCountProvider) > 0) return const ArchiveNote();
    if (ref.watch(firstStepsProvider) != null) return const FirstStepsNote();
    if (ref.watch(contactsNoteProvider)) return const ContactsNote();
    if (ref.watch(designNoteProvider)) return const DesignNote();
    return const SizedBox.shrink();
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
        showWeftMessage(context, l10n.deviceSyncOfferDone);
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
