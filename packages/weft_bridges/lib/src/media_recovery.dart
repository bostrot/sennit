import 'models.dart';

/// What a bridge said about media the homeserver no longer has.
enum MediaRecoveryStatus {
  /// There is a new address, in [MediaRecoveryAnswer.url].
  ready,

  /// The network or the user's phone was asked. Ask again to keep waiting.
  waiting,

  /// Not asked for yet, because of a limit.
  later,

  /// The user's phone did not answer.
  noAnswer,

  /// The network no longer has it either.
  gone,
}

/// The answer to `BridgeProvisioningClient.recoverMedia`.
class MediaRecoveryAnswer {
  const MediaRecoveryAnswer(this.status, {this.url, this.retryAfter});

  factory MediaRecoveryAnswer.fromJson(Map<String, Object?> json) {
    final url = json['url'];
    final wait = json['retry_after_ms'];
    final retryAfter = wait is num
        ? Duration(milliseconds: wait.toInt())
        : null;
    return switch (json['status']) {
      'ready' when url is String && url.startsWith('mxc://') =>
        MediaRecoveryAnswer(MediaRecoveryStatus.ready, url: url),
      'waiting' => MediaRecoveryAnswer(
        MediaRecoveryStatus.waiting,
        retryAfter: retryAfter,
      ),
      'later' => MediaRecoveryAnswer(
        MediaRecoveryStatus.later,
        retryAfter: retryAfter,
      ),
      'no_answer' => MediaRecoveryAnswer(
        MediaRecoveryStatus.noAnswer,
        retryAfter: retryAfter,
      ),
      'gone' => const MediaRecoveryAnswer(MediaRecoveryStatus.gone),
      _ => throw const BridgeException(
        'The bridge returned an unreadable response',
      ),
    };
  }

  final MediaRecoveryStatus status;

  /// An `mxc://` address of the plain file, also in encrypted rooms.
  final String? url;

  /// How long to wait before asking again.
  final Duration? retryAfter;
}

extension MediaRecoveryRefusal on BridgeException {
  /// Whether this is the answer of a bridge that cannot get media back.
  bool get mediaRecoveryUnsupported =>
      errorCode == 'M_UNRECOGNIZED' ||
      failure == BridgeFailure.notFound ||
      ((statusCode == 404 || statusCode == 405 || statusCode == 501) &&
          errorCode != 'M_NOT_FOUND');
}
