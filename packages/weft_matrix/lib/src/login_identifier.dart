/// What someone typed into the username field of a sign-in, read the way a
/// homeserver needs it.
///
/// People type their account in every shape they have seen it in: the bare
/// name, the full `@name:server` address someone sent them, or the e-mail
/// address a password manager offers for any field called "username". Each
/// is a different request to the server, and sending an e-mail address as a
/// username is answered with the same "wrong username or password" as a typo
/// in the password — which is how an account that is fine looks broken.
sealed class LoginIdentifier {
  const LoginIdentifier();

  /// Reads [input], or returns null when there is nothing to read.
  ///
  /// Surrounding whitespace is dropped: a phone keyboard appends a space to a
  /// picked suggestion, and an autofilled value can carry one too.
  static LoginIdentifier? parse(String input) {
    final text = input.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('@')) {
      final colon = text.indexOf(':');
      // `@name` without a server is a name someone typed with the at sign
      // they have seen in front of it.
      if (colon < 0) return _localpart(text.substring(1));
      final localpart = text.substring(1, colon);
      final server = text.substring(colon + 1).trim();
      if (localpart.isEmpty || server.isEmpty) return null;
      return MatrixIdLogin(localpart: localpart.toLowerCase(), server: server);
    }
    if (_email.hasMatch(text)) return EmailLogin(text);
    return _localpart(text);
  }

  static LoginIdentifier? _localpart(String text) =>
      text.isEmpty ? null : LocalpartLogin(text.toLowerCase());

  /// Something before an `@`, and a domain with a dot after it.
  static final _email = RegExp(r'^[^@\s:]+@[^@\s:]+\.[^@\s:.]+$');
}

/// A bare account name, on whichever server the form resolved.
///
/// Lowercased, because Matrix localparts are and a phone keyboard capitalises
/// the first letter of a name.
final class LocalpartLogin extends LoginIdentifier {
  const LocalpartLogin(this.localpart);

  final String localpart;

  @override
  bool operator ==(Object other) =>
      other is LocalpartLogin && other.localpart == localpart;

  @override
  int get hashCode => localpart.hashCode;

  @override
  String toString() => 'LocalpartLogin($localpart)';
}

/// A full Matrix ID, which names its own server.
final class MatrixIdLogin extends LoginIdentifier {
  const MatrixIdLogin({required this.localpart, required this.server});

  final String localpart;

  /// The server name after the colon, as typed: it may be delegated, and is
  /// resolved like the server field is.
  final String server;

  String get userId => '@$localpart:$server';

  @override
  bool operator ==(Object other) =>
      other is MatrixIdLogin &&
      other.localpart == localpart &&
      other.server == server;

  @override
  int get hashCode => Object.hash(localpart, server);

  @override
  String toString() => 'MatrixIdLogin($userId)';
}

/// An e-mail address, which only a server that keeps one on the account can
/// sign in with.
final class EmailLogin extends LoginIdentifier {
  const EmailLogin(this.address);

  final String address;

  @override
  bool operator ==(Object other) =>
      other is EmailLogin && other.address == address;

  @override
  int get hashCode => address.hashCode;

  @override
  String toString() => 'EmailLogin($address)';
}

/// Why a password sign-in was refused, where the refusal says more than
/// "it did not work".
enum PasswordLoginFailure {
  /// No account by that name on the server.
  noSuchUser,

  /// The account exists; the password is not its password.
  wrongPassword,

  /// Refused, and the server would not say which half was wrong.
  wrongCredentials,

  /// The server does not sign in with an e-mail address.
  emailUnsupported,

  deactivated,
  rateLimited,
}

class PasswordLoginException implements Exception {
  const PasswordLoginException(this.reason);

  final PasswordLoginFailure reason;

  @override
  String toString() => 'PasswordLoginException(${reason.name})';
}
