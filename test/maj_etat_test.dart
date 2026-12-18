import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/update_service.dart';

/// Ce que l'écran propose pour une version publiée : « Installer » dès que son
/// APK est là et complet, même si la fin du téléchargement est passée
/// inaperçue (REMPART-55).
void main() {
  const chemin = '/maj/rempart-165.apk';

  /// Rejoue la décision avec un état donné, et note ce qui a été demandé.
  Future<(String?, List<String>)> resoudre({
    String? drapeau,
    bool enCours = false,
    String? verifie,
  }) async {
    final appels = <String>[];
    final resultat = await resoudreApkPret(
      drapeau: () async {
        appels.add('drapeau');
        return drapeau;
      },
      enCours: () async {
        appels.add('enCours');
        return enCours;
      },
      verifier: () async {
        appels.add('verifier');
        return verifie;
      },
    );
    return (resultat, appels);
  }

  test('vérifié à la fin du téléchargement : installer, sans rien hacher', () async {
    final (resultat, appels) = await resoudre(drapeau: chemin);
    expect(resultat, chemin);
    expect(appels, ['drapeau']);
  });

  test('téléchargement en cours : rien à installer, fichier partiel épargné', () async {
    final (resultat, appels) = await resoudre(enCours: true, verifie: chemin);
    expect(resultat, isNull);
    expect(appels, isNot(contains('verifier')));
  });

  test(
    'fini application arrêtée, sans drapeau : vérifié à la réouverture, '
    'puis installer',
    () async {
      final (resultat, appels) = await resoudre(verifie: chemin);
      expect(resultat, chemin);
      expect(appels, ['drapeau', 'enCours', 'verifier']);
    },
  );

  test('APK abîmé ou absent : retour à « Télécharger »', () async {
    final (resultat, _) = await resoudre();
    expect(resultat, isNull);
  });
}
