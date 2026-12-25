/// Keeping photos taken with Sennit's camera button in the phone's photo
/// library, for people who switched that on.
///
/// A photo taken in a chat otherwise exists only as a temporary file and in
/// that chat. Off by default, per device: the permission behind it is this
/// device's too.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:weft_attachments/weft_attachments.dart';
import 'package:weft_store/weft_store.dart';

import '../services/attachments/attachment_picker.dart';
import '../services/attachments/photo_library.dart';
import 'a11y.dart';
import 'localisation.dart';
import 'providers.dart' show clockProvider;
import 'stores.dart';

/// Whether photos taken in Sennit also go to the photo library.
bool keepsCameraPhotos(SettingsStore settings) =>
    settings.getBool(WeftSettings.mediaKeepCameraPhotos, fallback: false);

/// Whether the switch is worth showing: there is a camera button, and a photo
/// library to add to.
final canKeepCameraPhotosProvider = FutureProvider<bool>((ref) async {
  final picker = ref.watch(attachmentPickerProvider);
  if (!picker.supports(AttachmentPickSource.camera)) return false;
  return ref.watch(photoLibraryProvider).isSupported();
});

/// Copies camera shots into the photo library, beside sending them.
///
/// Nothing here is awaited by a send, and nothing here throws: what went wrong
/// waits in [takeProblem] for a screen that can say it.
class CameraPhotoKeeper {
  CameraPhotoKeeper(this._ref);

  final Ref _ref;

  /// One after another, so the permission is asked for once.
  Future<void> _saving = Future.value();

  PhotoSaveProblem? _untold;

  /// The problem already reported. A full phone is said once, not once per
  /// photo, until a photo goes through again.
  PhotoSaveProblem? _told;

  /// Hands over what [source] returned. Keeps it only when it came from the
  /// camera and the switch is on.
  void onPicked(AttachmentPickSource source, List<AttachmentSource> files) {
    if (source != AttachmentPickSource.camera || !_isOn) return;
    for (final file in files) {
      final name = _nameFor(file.filename);
      _saving = _saving.then((_) => _save(File(file.filename), name));
    }
  }

  bool get _isOn {
    try {
      return keepsCameraPhotos(_ref.read(storesProvider).settings);
    } on Object {
      // The stores are not open; nobody can have switched it on.
      return false;
    }
  }

  /// `IMG_20260304_093000.jpg`, as a camera app would call it: the file itself
  /// has a random name, which is what the gallery would show.
  String _nameFor(String path) {
    final now = _ref.read(clockProvider)();
    String two(int n) => n.toString().padLeft(2, '0');
    final taken =
        '${now.year}${two(now.month)}${two(now.day)}'
        '_${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final extension = p.extension(path).toLowerCase();
    return 'IMG_$taken${extension.isEmpty ? '.jpg' : extension}';
  }

  Future<void> _save(File file, String name) async {
    // Switched off by a refusal while this one waited its turn.
    if (!_isOn) return;
    try {
      await _ref.read(photoLibraryProvider).addPhoto(file, name: name);
      _untold = _told = null;
    } on Object catch (error) {
      final problem = error is PhotoSaveException
          ? error.problem
          : PhotoSaveProblem.failed;
      debugPrint('weft: keeping a camera photo failed (${problem.name})');
      if (problem == PhotoSaveProblem.notAllowed) _set(on: false);
      if (problem != _told) _untold = problem;
    }
  }

  /// Turns the switch, asking for permission on the way to on. Answers false
  /// when that was refused, and the switch stays off.
  Future<bool> turn({required bool on}) async {
    if (on && !await _ref.read(photoLibraryProvider).requestAccess()) {
      return false;
    }
    _untold = _told = null;
    _set(on: on);
    return true;
  }

  void _set({required bool on}) {
    _ref
        .read(storesProvider)
        .settings
        .setBool(WeftSettings.mediaKeepCameraPhotos, value: on);
    _ref.read(settingsRevisionProvider.notifier).bump();
  }

  /// What went wrong since the last call, once the photos handed over so far
  /// are done; null when nothing did.
  Future<PhotoSaveProblem?> takeProblem() async {
    await _saving;
    final problem = _untold;
    _untold = null;
    if (problem != null) _told = problem;
    return problem;
  }
}

final cameraPhotoKeeperProvider = Provider<CameraPhotoKeeper>(
  CameraPhotoKeeper.new,
);

/// Says that a photo did not reach the photo library, if one did not.
///
/// For after the sheet the photo was sent from has closed: a message shown
/// while it is open sits behind it.
Future<void> tellIfPhotoNotKept(BuildContext context) async {
  final keeper = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(cameraPhotoKeeperProvider);
  await keeper._saving;
  // Left for the next screen when this one is gone.
  if (!context.mounted) return;
  final problem = await keeper.takeProblem();
  if (problem == null || !context.mounted) return;
  showWeftMessage(context, photoProblemText(context.l10n, problem));
}

String photoProblemText(AppL10n l10n, PhotoSaveProblem problem) =>
    switch (problem) {
      PhotoSaveProblem.notAllowed => l10n.keepPhotosNotAllowed,
      PhotoSaveProblem.noSpace => l10n.keepPhotosNoSpace,
      PhotoSaveProblem.failed => l10n.keepPhotosFailed,
    };
