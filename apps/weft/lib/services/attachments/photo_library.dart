/// Adding a photo to the phone's own photo library.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Why a photo did not reach the photo library.
enum PhotoSaveProblem {
  /// The person said no, or the device forbids it.
  notAllowed,

  /// The device is full.
  noSpace,

  /// Anything else.
  failed,
}

/// A photo the photo library did not take. Carries no path: it may be logged.
class PhotoSaveException implements Exception {
  const PhotoSaveException(this.problem);

  final PhotoSaveProblem problem;

  @override
  String toString() => 'PhotoSaveException(${problem.name})';
}

/// The phone's photo library, write-only.
///
/// An interface because the real one is a method channel, which no widget test
/// can reach.
abstract class PhotoLibrary {
  /// Whether this device has a photo library Sennit can add to without a
  /// permission that reaches further than adding.
  Future<bool> isSupported();

  /// Asks for permission to add photos, where the platform wants one, and
  /// answers whether it is there. Shows the system's question at most once
  /// ever; after that it only reports the answer.
  Future<bool> requestAccess();

  /// Copies [file] byte for byte into the library under [name].
  ///
  /// Asks for permission first when that never happened. Throws
  /// [PhotoSaveException] when the photo could not be added.
  Future<void> addPhoto(File file, {required String name});
}

/// MediaStore on Android, PhotoKit with add-only access on iOS, nothing
/// elsewhere.
class PlatformPhotoLibrary implements PhotoLibrary {
  const PlatformPhotoLibrary();

  @visibleForTesting
  static const channel = MethodChannel('com.bostrot.weft/photo_library');

  static bool get _isMobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  Future<bool> isSupported() => _ask('isSupported');

  @override
  Future<bool> requestAccess() => _ask('requestAccess');

  Future<bool> _ask(String method) async {
    if (!_isMobile) return false;
    try {
      return await channel.invokeMethod<bool>(method) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> addPhoto(File file, {required String name}) async {
    try {
      await channel.invokeMethod<void>('addPhoto', {
        'path': file.path,
        'name': name,
      });
    } on PlatformException catch (e) {
      throw PhotoSaveException(switch (e.code) {
        'not_allowed' => PhotoSaveProblem.notAllowed,
        'no_space' => PhotoSaveProblem.noSpace,
        _ => PhotoSaveProblem.failed,
      });
    } on MissingPluginException {
      throw const PhotoSaveException(PhotoSaveProblem.failed);
    }
  }
}

final photoLibraryProvider = Provider<PhotoLibrary>(
  (ref) => const PlatformPhotoLibrary(),
);
