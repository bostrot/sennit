import 'package:meta/meta.dart';

import 'api_keys.dart';

/// The app's settings, for a caller of the tools.
///
/// One implementation serves the AI in the app and every program connected
/// over HTTP. It decides what may be changed, what waits for the user's tap
/// in Sennit and what no caller can change; nothing a caller passes can
/// answer for the user.
abstract interface class WeftMcpSettings {
  /// The settings that match `query`, with what they are set to.
  Future<McpSettingsResult> find(McpApiKey caller, Map<String, Object?> args);

  /// Sets `setting` to `value`, or puts it in front of the user.
  Future<McpSettingsResult> change(McpApiKey caller, Map<String, Object?> args);

  /// Takes back the last change.
  Future<McpSettingsResult> undo(McpApiKey caller, Map<String, Object?> args);
}

/// What became of a call.
enum McpSettingsStatus {
  listed('ok'),
  changed('changed'),
  undone('undone'),

  /// It was set to that already.
  unchanged('unchanged'),

  /// Nothing happened yet: the user has it in front of them in Sennit.
  waitingForUser('waiting_for_user'),

  /// The user said no.
  refused('refused_by_user'),

  /// The user did not answer in time. Nothing changed, and nothing will.
  timedOut('not_confirmed_in_time'),

  /// Only the user can do this, on its page in Sennit.
  onlyUser('only_the_user_can'),

  /// Nothing happened, and [McpSettingsResult.message] says why.
  notDone('not_done');

  const McpSettingsStatus(this.id);
  final String id;

  /// Whether the call did what it was for, or may still.
  bool get ok => switch (this) {
    listed || changed || undone || unchanged || waitingForUser => true,
    refused || timedOut || onlyUser || notDone => false,
  };
}

/// The answer to a [WeftMcpSettings] call.
@immutable
class McpSettingsResult {
  const McpSettingsResult(
    this.status,
    this.message, {
    this.setting,
    this.data = const {},
  });

  const McpSettingsResult.refused(this.message, {this.setting})
    : status = McpSettingsStatus.notDone,
      data = const {};

  final McpSettingsStatus status;

  /// For the caller to go by, in the app's own words.
  final String message;

  /// The setting it is about, by its id: for the audit log.
  final String? setting;
  final Map<String, Object?> data;

  Map<String, Object?> toJson() => {
    'status': status.id,
    'message': message,
    ...data,
  };
}
