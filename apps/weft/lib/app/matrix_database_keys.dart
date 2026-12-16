import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// The Matrix database's key, in the platform keychain beside Sennit's other
/// credentials. See `openWeftMatrixDatabase` for what happens without it.
class KeychainMatrixDatabaseKeys implements MatrixDatabaseKeyStore {
  KeychainMatrixDatabaseKeys([SecretStore? secrets])
    : _secrets = secrets ?? SecretStore();

  final SecretStore _secrets;

  @override
  Future<String?> read() => _secrets.readMatrixDatabaseKey();

  @override
  Future<void> write(String key) => _secrets.writeMatrixDatabaseKey(key);
}
