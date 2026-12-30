import 'package:weft/app/outgoing_notices.dart';

/// Counts what would have been a notification.
class SilentOutgoingNotices implements OutgoingNotices {
  final List<String> asked = [];
  int notSentCount = 0;

  @override
  Future<void> asks(String client) async => asked.add(client);
  @override
  Future<void> answered() async {}
  @override
  Future<void> notSent() async => notSentCount++;
}
