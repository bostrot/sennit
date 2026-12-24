import 'package:flutter/widgets.dart';
import 'package:weft/app/first_start.dart';

/// Stand-ins for what `main.dart` binds, for a test of the pages around them.
FirstStartParts fakeFirstStartParts({
  Widget Function(VoidCallback onConnected)? messengers,
}) => FirstStartParts(
  inboxPreview: (design) => Text('preview ${design.id}'),
  messengers: messengers ?? (_) => const SizedBox.shrink(),
  callApps: (_) => const SizedBox.shrink(),
  notificationSettings: (_) => const SizedBox.shrink(),
  explainPush: (_) async => null,
);
