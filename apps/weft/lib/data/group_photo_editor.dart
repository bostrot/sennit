import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';

/// Sets or removes the picture everyone in a group sees.
///
/// A narrow interface for the reason `LinkPreviewSender` gives: only the
/// Matrix repository has rooms whose picture can be changed, and the fakes
/// that `implements ChatRepository` should not each have to grow methods they
/// would answer with nothing. The chat info asks `repository is
/// GroupPhotoEditor` and shows no photo controls when it is not — demo mode,
/// Sennit Web, SMS.
abstract interface class GroupPhotoEditor {
  /// Whether the local user may change [chatId]'s picture: it is a group,
  /// their power level in its room allows `m.room.avatar`, and no bridge
  /// behind it has said it turns the change away.
  bool canChangeGroupPhoto(String chatId);

  /// Puts [png] up as [chatId]'s picture, or takes the picture away when
  /// null.
  ///
  /// On a bridged group the bridge carries the change to the network; when
  /// it says it could not, this throws a [GroupPhotoRejectedException] — the
  /// picture then stands on Matrix alone.
  Future<void> setGroupPhoto(String chatId, Uint8List? png);
}

/// A bridge answered a new group photo with a refusal.
class GroupPhotoRejectedException implements Exception {
  const GroupPhotoRejectedException(this.network, {this.reason});

  /// The network whose bridge refused, to name in the message.
  final ChatNetwork network;

  /// The bridge's own words, for the log. Not user-facing.
  final String? reason;

  @override
  String toString() =>
      'GroupPhotoRejectedException: ${network.label} refused ($reason)';
}
