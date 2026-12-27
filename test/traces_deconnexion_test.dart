import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/services/auth_service.dart';

/// Chaque compte passé sur un appareil y laissait son mot de passe Matrix,
/// de quoi ouvrir une session sans passer par Supabase (REMPART-95).
void main() {
  test('la déconnexion efface les mots de passe Matrix, et eux seuls',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    FlutterSecureStorage.setMockInitialValues({
      'matrix_password_un': 'x',
      'matrix_password_deux': 'y',
      'autre': 'z',
    });
    const stockage = FlutterSecureStorage();

    await effacerMotsDePasseMatrix(stockage);

    expect((await stockage.readAll()).keys, ['autre']);
  });
}
