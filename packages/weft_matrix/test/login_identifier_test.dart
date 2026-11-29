import 'package:flutter_test/flutter_test.dart';
import 'package:weft_matrix/weft_matrix.dart';

void main() {
  group('LoginIdentifier.parse', () {
    test('a bare name is a localpart, lowercased and trimmed', () {
      expect(LoginIdentifier.parse('joanne'), const LocalpartLogin('joanne'));
      expect(
        LoginIdentifier.parse('  Joanne '),
        const LocalpartLogin('joanne'),
      );
    });

    test('an at sign without a server is still a localpart', () {
      expect(LoginIdentifier.parse('@joanne'), const LocalpartLogin('joanne'));
    });

    test('a full Matrix ID names its own server', () {
      expect(
        LoginIdentifier.parse(' @Joanne:matrix.aachen.dev '),
        const MatrixIdLogin(localpart: 'joanne', server: 'matrix.aachen.dev'),
      );
      expect(
        LoginIdentifier.parse('@joanne:example.org:8448'),
        const MatrixIdLogin(localpart: 'joanne', server: 'example.org:8448'),
      );
    });

    test('an e-mail address is read as one, not as a username', () {
      expect(
        LoginIdentifier.parse('joanne.t@gmail.com '),
        const EmailLogin('joanne.t@gmail.com'),
      );
    });

    test('nothing to read is null', () {
      expect(LoginIdentifier.parse(''), isNull);
      expect(LoginIdentifier.parse('   '), isNull);
      expect(LoginIdentifier.parse('@'), isNull);
      expect(LoginIdentifier.parse('@:matrix.aachen.dev'), isNull);
      expect(LoginIdentifier.parse('@joanne:'), isNull);
    });

    test('a name with an at sign but no domain is not an e-mail', () {
      expect(
        LoginIdentifier.parse('joanne@home'),
        const LocalpartLogin('joanne@home'),
      );
    });
  });
}
