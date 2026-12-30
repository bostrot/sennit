import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../services/notifications/notification_permission.dart';
import '../services/notifications/push_registration.dart'
    show NotificationPlatform;
import 'localisation.dart';
import 'notification_providers.dart';
import 'stores.dart';

/// Offers notifications to someone who has them off and just started a task
/// that takes a while, once. The task runs whatever they answer.
Future<void> askForTaskNotifications(
  BuildContext context,
  WidgetRef ref,
) async {
  if (!NotificationPlatform.isAndroid && !NotificationPlatform.isIOS) return;
  final settings = ref.read(storesProvider).settings;
  if (settings.getBool(WeftSettings.notifyTaskAsked)) return;
  if (await notificationsAllowed() != false || !context.mounted) return;

  settings.setBool(WeftSettings.notifyTaskAsked, value: true);
  final wanted = await showWeftPanel<bool>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => const TaskNotificationsSheet(),
  );
  if (wanted != true || !context.mounted) return;

  // The system asks only once; after that its own page is the only place.
  if (notificationPermissionAsked(settings)) {
    await openNotificationSystemSettings();
    return;
  }
  markNotificationPermissionAsked(settings);
  final service = await ref.read(notificationServiceProvider.future);
  await service?.requestPermission();
}

/// What a notification is good for while something long runs.
@visibleForTesting
class TaskNotificationsSheet extends StatelessWidget {
  const TaskNotificationsSheet({super.key});

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.xl,
        0,
        WeftSpace.xl,
        WeftSpace.xl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.l10n.longTaskNotifyTitle,
            style: context.text.headlineSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: WeftSpace.md),
          Text(
            context.l10n.longTaskNotifyBody,
            style: context.text.bodyMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: WeftSpace.xl),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(
              context.l10n.notificationRationaleAccept,
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: WeftSpace.sm),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonNotNow, textAlign: TextAlign.center),
          ),
        ],
      ),
    ),
  );
}
