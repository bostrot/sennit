import 'package:weft_domain/weft_domain.dart' show ChatNetwork;
import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

/// When this device last asked what stopped somebody from connecting a
/// messenger, and about which ones. Never leaves the device.
class ConnectQuestionLog {
  const ConnectQuestionLog(this._settings, this._clock);

  final SettingsStore _settings;
  final DateTime Function() _clock;

  /// The least time between two questions, whichever messenger.
  static const Duration gap = Duration(days: 30);

  static const String _key = WeftSettings.attentionConnectQuestion;

  Set<String> get _networks => switch (_settings.getJson(_key)?['networks']) {
    final List<Object?> list => list.whereType<String>().toSet(),
    _ => const {},
  };

  /// Whether [network] may be asked about: once ever, and not within [gap] of
  /// another one.
  bool free(ChatNetwork network) {
    if (_networks.contains(network.id)) return false;
    final at = _settings.getJson(_key)?['at'];
    if (at is! int) return true;
    final now = _clock().millisecondsSinceEpoch;
    // The clock was wrong then: the wait starts now, or it might never end.
    if (at > now) _write(now, _networks);
    return at <= now && now - at >= gap.inMilliseconds;
  }

  /// The question about [network] is on screen.
  void asked(ChatNetwork network) =>
      _write(_clock().millisecondsSinceEpoch, {..._networks, network.id});

  void _write(int at, Set<String> networks) =>
      _settings.setJson(_key, {'at': at, 'networks': networks.toList()});
}
