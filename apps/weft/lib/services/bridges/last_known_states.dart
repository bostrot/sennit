import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

/// What each bridge last answered about the account, so a messenger does not
/// read as disconnected while it is being asked again.
///
/// Kept on this device, under the one account it was said to: another
/// account reads nothing, and signing out removes it.
class LastKnownStates {
  LastKnownStates(this._settings, this.account);

  final SettingsStore _settings;

  /// The Matrix id the answers belong to.
  final String account;

  Map<String, Object?> _entries() {
    final json = _settings.getJson(WeftSettings.lastKnownBridgeStates);
    if (json == null || json['account'] != account) return const {};
    final entries = json['bridges'];
    return entries is Map<String, Object?> ? entries : const {};
  }

  /// The last answer filed under [key], or null when there never was one.
  BridgeWhoami? of(String key) {
    final logins = _entries()[key];
    if (logins is! List) return null;
    return BridgeWhoami(
      logins: [
        for (final login in logins.whereType<Map>())
          BridgeLogin(
            id: '${login['id']}',
            state:
                BridgeLoginState.values.asNameMap()[login['state']] ??
                BridgeLoginState.unknown,
            name: login['name'] as String?,
            remoteUsername: login['username'] as String?,
            phoneAway: login['phoneAway'] == true,
          ),
      ],
    );
  }

  void save(String key, BridgeWhoami whoami) =>
      _settings.setJson(WeftSettings.lastKnownBridgeStates, {
        'account': account,
        'bridges': {
          ..._entries(),
          key: [
            for (final login in whoami.logins)
              {
                'id': login.id,
                'state': login.state.name,
                'name': login.label,
                'username': ?login.remoteUsername,
                if (login.phoneAway) 'phoneAway': true,
              },
          ],
        },
      });

  /// The networks that had an account signed in when last asked.
  Set<ChatNetwork> get connected => {
    for (final key in _entries().keys)
      if (ChatNetwork.fromId(key) case final network
          when network != ChatNetwork.unknown &&
              (of(key)?.hasActiveLogin ?? false))
        network,
  };

  static void forget(SettingsStore settings) =>
      settings.remove(WeftSettings.lastKnownBridgeStates);
}
