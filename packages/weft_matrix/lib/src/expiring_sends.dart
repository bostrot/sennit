import 'package:matrix/matrix.dart' as sdk;

/// Messages that may go out only until a certain time.
///
/// The SDK goes on trying for a while, and an app that is stopped in between
/// goes on where it was, hours or days later. So the time is looked at right
/// before a message is handed to the server, every time.
mixin ExpiringSends on sdk.Client {
  final Map<String, DateTime> _until = {};

  @override
  Future<String> sendMessage(
    String roomId,
    String eventType,
    String txnId,
    Map<String, Object?> body,
  ) async {
    final until = _until[txnId];
    if (until != null && !DateTime.now().isBefore(until)) {
      // The kind the SDK does not try again.
      throw sdk.MatrixException.fromJson({
        'errcode': 'M_UNKNOWN',
        'error': 'Too late for this message',
      });
    }
    return super.sendMessage(roomId, eventType, txnId, body);
  }
}

/// Runs [send], which sends a message as [txid] through [client], and lets
/// nothing of it out from [until] on. Null when it did not go out.
Future<String?> sendUntil(
  sdk.Client client,
  String txid,
  DateTime until,
  Future<String?> Function() send,
) async {
  if (!DateTime.now().isBefore(until)) return null;
  if (client is! ExpiringSends) return send();
  client._until[txid] = until;
  try {
    return await send();
  } finally {
    client._until.remove(txid);
  }
}
