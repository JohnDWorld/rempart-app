import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rempart_app/core/utils/appairage_crypto.dart';
import 'package:rempart_app/core/utils/nom_utilisateur.dart';
import 'package:rempart_app/data/services/appairage_service.dart';
import 'package:rempart_app/presentation/widgets/chat/message_riche.dart';

void main() {
  final appairage = Appairage(
    id: 'a-B_9',
    secret: Uint8List.fromList(List.generate(32, (i) => i)),
    duree: const Duration(minutes: 2),
  );
  final lien = AppairageService.contenuQr(appairage);

  test('le code est un lien dont le secret reste après le #', () {
    final uri = Uri.parse(lien);
    expect(uri.host, 'app.rempart-messenger.fr');
    expect(uri.path, '/connecter/');
    expect(uri.query, isEmpty);
    final code = AppairageService.lireCode(lien)!;
    expect(code.id, 'a-B_9');
    expect(code.secret, secretEnTexte(appairage.secret));
    expect(nomDepuisLienContact(lien), isNull);
  });

  test('le téléphone et le nouvel appareil conviennent de la session', () {
    final ici = idSessionMatrix(appairage.secret);
    // Relu du code scanné, c'est le même.
    final code = AppairageService.lireCode(lien)!;
    expect(idSessionMatrix(secretDepuisTexte(code.secret)), ici);
    expect(ici, matches(r'^QR[0-9A-F]{16}$'));
    expect(idSessionMatrix(tirerSecret()), isNot(ici));
  });

  test('tout le reste est écarté', () {
    for (final autre in [
      'https://exemple.fr/connecter/#id=a&s=b',
      'http://app.rempart-messenger.fr/connecter/#id=a&s=b',
      'https://app.rempart-messenger.fr/contact/marie',
      'https://app.rempart-messenger.fr/connecter/',
      'https://app.rempart-messenger.fr/connecter/#id=a',
      'https://app.rempart-messenger.fr/connecter/#id=a&s=%ff',
      '{"v":1,"id":"a","s":"b"}',
      'bonjour',
    ]) {
      expect(AppairageService.lireCode(autre), isNull, reason: autre);
    }
  });

  test('dans un message, un lien de connexion ne se touche pas', () {
    for (final piege in [
      lien,
      'HTTPS://APP.REMPART-MESSENGER.FR/connecter/#id=a&s=b',
      'http://app.rempart-messenger.fr/connecter',
      'https://app.rempart-messenger.fr/%63onnecter/#id=a&s=b',
    ]) {
      expect(lienOuvrable(piege), isFalse, reason: piege);
    }
    expect(lienOuvrable('https://app.rempart-messenger.fr/contact/marie'),
        isTrue);
    final spans = spansAvecLiens(
      texte: 'ouvre $lien puis https://exemple.fr',
      style: const TextStyle(),
      couleurLien: Colors.blue,
      reconnaisseur: (_) => TapGestureRecognizer(),
    );
    expect(
      spans.cast<TextSpan>().where((s) => s.recognizer != null).map((s) => s.text),
      ['https://exemple.fr'],
    );
    expect(spans.cast<TextSpan>().map((s) => s.text).join(),
        'ouvre $lien puis https://exemple.fr');
  });

  test('rien n’approuve sans passer par le scanner', () {
    final appelants = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => f.readAsStringSync().contains('.approuver('))
        .map((f) => f.uri.pathSegments.last)
        .toList();
    expect(appelants, ['connexion_appareil.dart']);
  });

  test('Android remet ces liens à l’application', () {
    final manifeste =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifeste, contains('android:pathPrefix="/connecter/"'));
    expect(File('web/connecter/index.html').existsSync(), isTrue);
  });
}
