import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/a11y.dart';
import '../../app/camera_photos.dart';
import '../../app/localisation.dart';
import '../../app/stores.dart';
import '../../services/attachments/photo_library.dart';

/// The switch for keeping photos taken in Sennit in the photo library.
///
/// Draws nothing where there is no camera button, so it can sit in any list.
class KeepPhotosTile extends ConsumerWidget {
  const KeepPhotosTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    if (ref.watch(canKeepCameraPhotosProvider).value != true) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    return SwitchListTile(
      title: Text(l10n.keepPhotosTitle),
      subtitle: Text(l10n.keepPhotosSubtitle),
      value: keepsCameraPhotos(ref.watch(storesProvider).settings),
      onChanged: (value) async {
        final done = await ref.read(cameraPhotoKeeperProvider).turn(on: value);
        if (done || !context.mounted) return;
        showWeftMessage(
          context,
          photoProblemText(l10n, PhotoSaveProblem.notAllowed),
        );
      },
      contentPadding: EdgeInsets.zero,
    );
  }
}
