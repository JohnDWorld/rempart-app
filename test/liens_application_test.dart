import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Un gestionnaire de mots de passe ne propose dans l'application les
/// identifiants enregistrés pour le site que si le site le déclare, par la
/// relation `get_login_creds` de son `.well-known/assetlinks.json`. Proton
/// Pass lit celui du domaine RACINE (rempart-messenger.fr), jamais celui de
/// `app.` : sans lui, il ne trouvait aucun identifiant dans l'application
/// (REMPART-52).
void main() {
  const relation = 'delegate_permission/common.get_login_creds';

  List<dynamic> lire(String chemin) =>
      jsonDecode(File(chemin).readAsStringSync()) as List<dynamic>;

  final applicationId = RegExp('applicationId = "([^"]+)"')
      .firstMatch(File('android/app/build.gradle.kts').readAsStringSync())!
      .group(1);

  final fichiers = {
    'site principal': '../rempart-backend/web/.well-known/assetlinks.json',
    'version web': 'web/.well-known/assetlinks.json',
  };

  /// La cible de la déclaration `get_login_creds` du fichier.
  Map<String, dynamic> cible(String chemin) =>
      lire(chemin).cast<Map<String, dynamic>>().singleWhere(
            (d) => (d['relation'] as List).contains(relation),
          )['target']
          as Map<String, dynamic>;

  for (final MapEntry(key: nom, value: chemin) in fichiers.entries) {
    test('$nom : l’application reçoit les identifiants du site', () {
      expect(cible(chemin)['namespace'], 'android_app');
      expect(cible(chemin)['package_name'], applicationId);
      expect(cible(chemin)['sha256_cert_fingerprints'], isNotEmpty);
    });
  }

  test('les deux fichiers nomment la même clé de signature', () {
    final [site, web] = [
      for (final chemin in fichiers.values)
        cible(chemin)['sha256_cert_fingerprints'],
    ];
    expect(site, web);
  });

  test('l’application renvoie au fichier du site principal', () {
    final declaration = File(
      'android/app/src/main/res/values/asset_statements.xml',
    ).readAsStringSync();
    expect(
      declaration,
      contains('https://rempart-messenger.fr/.well-known/assetlinks.json'),
    );
    expect(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
      contains('@string/asset_statements'),
    );
  });
}
