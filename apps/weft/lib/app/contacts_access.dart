import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/contacts/device_contacts.dart';
import 'a11y.dart';
import 'localisation.dart';
import 'stores.dart';

/// Says how a request for the address book ended, when it did not end well.
///
/// A refusal for good gets the system settings as its action: Android will not
/// show the prompt again, so a button that asks again would do nothing.
void showContactsAccessResult(BuildContext context, ContactsAccess access) {
  switch (access) {
    case ContactsAccess.granted:
      return;
    case ContactsAccess.denied:
      showWeftMessage(context, context.l10n.settingsContactsDenied);
    case ContactsAccess.blocked:
      showWeftMessage(
        context,
        context.l10n.contactsBlocked,
        action: SnackBarAction(
          label: context.l10n.commonSettings,
          onPressed: () =>
              unawaited(FlutterContacts.permissions.openSettings()),
        ),
      );
  }
}

/// Asks for the address book from a tap, and reports a refusal.
Future<void> requestDeviceContacts(BuildContext context, WidgetRef ref) async {
  final settings = ref.read(storesBootstrapProvider).value?.settings;
  if (settings == null) return;
  final access = await enableDeviceContacts(
    settings,
    onChanged: ref.read(settingsRevisionProvider.notifier).bump,
  );
  if (context.mounted) showContactsAccessResult(context, access);
}
