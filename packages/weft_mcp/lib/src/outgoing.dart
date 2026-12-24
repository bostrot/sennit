import 'package:meta/meta.dart';

import 'api_keys.dart';

/// Everything a caller of the tools can write to people, now or later.
///
/// One implementation serves the AI in the app and every program connected
/// over HTTP. It decides whether the user is asked first; nothing a caller
/// passes can answer for them.
abstract interface class WeftMcpOutgoing {
  Future<McpOutgoingResult> send(McpApiKey caller, Map<String, Object?> args);
  Future<McpOutgoingResult> schedule(
    McpApiKey caller,
    Map<String, Object?> args,
  );
  Future<McpOutgoingResult> changeScheduled(
    McpApiKey caller,
    Map<String, Object?> args,
  );
  Future<McpOutgoingResult> cancelScheduled(
    McpApiKey caller,
    Map<String, Object?> args,
  );
  Future<McpOutgoingResult> listScheduled(
    McpApiKey caller,
    Map<String, Object?> args,
  );
  Future<McpOutgoingResult> listBroadcastLists(
    McpApiKey caller,
    Map<String, Object?> args,
  );
}

/// What became of a call.
enum McpOutgoingStatus {
  /// Nothing happened yet: the user has it in front of them in Sennit.
  waitingForUser('waiting_for_user'),
  sent('sent'),
  scheduled('scheduled'),
  changed('changed'),
  cancelled('cancelled'),

  /// A list was asked for.
  listed('ok'),

  /// Nothing happened, and [McpOutgoingResult.message] says why.
  notDone('not_done');

  const McpOutgoingStatus(this.id);
  final String id;
}

/// The answer to a [WeftMcpOutgoing] call.
@immutable
class McpOutgoingResult {
  const McpOutgoingResult(this.status, this.message, [this.data = const {}]);

  /// Nothing was done.
  const McpOutgoingResult.refused(this.message, [this.data = const {}])
    : status = McpOutgoingStatus.notDone;

  final McpOutgoingStatus status;

  /// For the caller to go by. In the app's words only: names and texts are in
  /// [data], where a model is told they come from others.
  final String message;
  final Map<String, Object?> data;

  Map<String, Object?> toJson() => {
    'status': status.id,
    'message': message,
    ...data,
  };
}
