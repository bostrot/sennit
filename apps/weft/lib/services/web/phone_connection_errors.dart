/// Why the browser could not reach its phone, for the connect screen.
enum PhoneConnectionProblem {
  /// This browser was never paired: open the QR code on the phone.
  notPaired,

  /// The phone did not answer: Sennit Web is off there, or the phone is
  /// asleep or on another network.
  unreachable,

  /// The phone answered but has too many connections open; the page tries again
  /// by itself.
  crowded,

  /// The phone's app and this page are different versions.
  versionMismatch,
}

/// The WebSocket close code for "try again later": 1013 in the standard, here
/// from the range for apps, since `dart:io` sends no 1013.
const int kTryAgainLater = 4013;

class PhoneConnectionException implements Exception {
  const PhoneConnectionException(this.problem);
  final PhoneConnectionProblem problem;

  @override
  String toString() => 'PhoneConnectionException(${problem.name})';
}
