import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';
import '../../services/audio/voice_earpiece.dart';

/// Whether voice messages move to the earpiece at the ear. Nothing on a
/// device without the sensor.
class RaiseToListenToggle extends ConsumerWidget {
  const RaiseToListenToggle({super.key, this.contentPadding});

  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!(ref.watch(raiseToListenSupportedProvider).value ?? false)) {
      return const SizedBox.shrink();
    }
    return SwitchListTile(
      contentPadding: contentPadding,
      title: Text(context.l10n.raiseToListenTitle),
      subtitle: Text(context.l10n.raiseToListenSubtitle),
      value: ref.watch(raiseToListenProvider),
      onChanged: (value) {
        ref
            .read(storesProvider)
            .settings
            .setBool(WeftSettings.raiseToListen, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}
