import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

/// The root widget listens to the notification settings on its first frame,
/// before the stores are open. They must not stay at their defaults: quiet
/// hours and the main switch looked off after every start, and the iPhone
/// extension was told so.
void main() {
  test(
    'settings read before the stores are open arrive once they are',
    () async {
      final opening = Completer<WeftStores>();
      final container = ProviderContainer(
        overrides: [
          storesBootstrapProvider.overrideWith((ref) => opening.future),
        ],
      );
      addTearDown(container.dispose);
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      stores.settings.setJson(
        WeftSettings.notifyPolicy,
        NotificationPolicy(
          enabled: false,
          quietHours: const QuietHours(startMinute: 1320, endMinute: 420),
        ).toJson(),
      );

      final seen = <NotificationPolicy>[];
      container.listen(
        notificationPolicyProvider,
        (_, next) => seen.add(next),
        fireImmediately: true,
      );
      expect(seen.single.enabled, isTrue);

      opening.complete(stores);
      await pumpEventQueue();

      expect(seen.last.enabled, isFalse);
      expect(seen.last.quietHours?.startMinute, 1320);

      // A change made now keeps what was stored.
      container.read(notificationPolicyProvider.notifier).muteChat('!a:x');
      final saved = NotificationPolicy.fromJson(
        stores.settings.getJson(WeftSettings.notifyPolicy),
      );
      expect(saved.enabled, isFalse);
      expect(saved.quietHours?.endMinute, 420);
    },
  );
}
