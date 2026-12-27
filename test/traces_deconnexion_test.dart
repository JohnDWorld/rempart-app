import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/enregistrement_photos.dart';
import 'package:rempart_app/data/services/matrix_service.dart';
import 'package:rempart_app/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  test('les bots et l’enregistrement des photos ne passent pas au suivant',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({
      'enregistrement_photos_depuis': 1,
    });
    await EnregistrementPhotos.instance.charger();
    MatrixService.instance.definirMesBots(['@agent_bot:rempart.test']);

    await MatrixService.instance.logout();

    // Les invitations de ses agents ne s'acceptent plus d'office, et les
    // photos du compte suivant ne sortent pas du chiffrement sans son choix.
    expect(
      MatrixService.instance.estUnDeMesBots('@agent_bot:rempart.test'),
      isFalse,
    );
    expect(EnregistrementPhotos.instance.actif, isFalse);
  });
}
