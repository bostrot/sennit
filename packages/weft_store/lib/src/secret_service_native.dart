import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

const _name = 'org.freedesktop.secrets';

/// Whether this Linux session has a secret service, running or started on
/// demand; null when the session bus cannot be asked.
///
/// The bus itself is asked because the errors of the storage plugin do not
/// tell: a missing service, one that crashed and a cancelled password prompt
/// all come with the same code, and with words that differ between buses.
Future<bool?> secretServiceThere() async {
  final address = _sessionBus();
  if (address == null) return null;
  return secretServiceOn(address);
}

/// [secretServiceThere] for the bus at [address].
@visibleForTesting
Future<bool?> secretServiceOn(String address) async {
  DBusClient? client;
  try {
    client = DBusClient(DBusAddress(address));
    return await _ask(client).timeout(const Duration(seconds: 3));
  } on Object catch (error) {
    debugPrint('weft: keychain: no session bus: ${error.runtimeType}');
    return null;
  } finally {
    try {
      await client?.close();
    } on Object {
      // It never connected.
    }
  }
}

Future<bool> _ask(DBusClient client) async =>
    await client.nameHasOwner(_name) ||
    (await client.listActivatableNames()).contains(_name);

/// Where the plugin's library looks first, too. The D-Bus package's own
/// default does not know `XDG_RUNTIME_DIR`.
String? _sessionBus() {
  final environment = Platform.environment;
  final address = environment['DBUS_SESSION_BUS_ADDRESS'];
  if (address != null && address.isNotEmpty) return address;
  final runtime = environment['XDG_RUNTIME_DIR'];
  if (runtime == null || runtime.isEmpty) return null;
  return 'unix:path=$runtime/bus';
}
