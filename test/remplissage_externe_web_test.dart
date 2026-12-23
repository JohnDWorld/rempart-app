@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/core/remplissage_externe.dart';
import 'package:web/web.dart' as web;

// Dans un vrai navigateur : `flutter test --platform chrome <ce fichier>`.
// Rejoue ce que fait Proton Pass : focus du champ, valeur posée, puis un
// événement `input` fabriqué (donc `isTrusted` faux).

web.HTMLInputElement _champ(String autocomplete) {
  final champ = web.HTMLInputElement()..autocomplete = autocomplete;
  web.document.body!.append(champ);
  return champ;
}

void _remplirCommeUneExtension(web.HTMLInputElement champ, String valeur) {
  champ
    ..focus()
    ..value = valeur
    ..dispatchEvent(web.Event('input', web.EventInit(bubbles: true)));
}

void main() {
  late List<String> identifiants;
  late List<String> motsDePasse;
  late List<String> nouveaux;
  late void Function() arreter;

  setUp(() {
    identifiants = [];
    motsDePasse = [];
    nouveaux = [];
    arreter = ecouterRemplissageExterne(
      surIdentifiant: identifiants.add,
      surMotDePasse: motsDePasse.add,
      surNouveauMotDePasse: nouveaux.add,
    );
  });

  tearDown(() {
    arreter();
    web.document.body!.innerHTML = ''.toJS;
  });

  test("relaie l'identifiant et le mot de passe écrits par une extension", () {
    _remplirCommeUneExtension(_champ('username'), 'alice@exemple.fr');
    _remplirCommeUneExtension(_champ('current-password'), 'factice');

    expect(identifiants.last, 'alice@exemple.fr');
    expect(motsDePasse.last, 'factice');
  });

  test('relaie un mot de passe engendré pour le nouveau champ', () {
    _remplirCommeUneExtension(_champ('new-password'), 'engendre');

    expect(nouveaux.last, 'engendre');
    expect(motsDePasse, isEmpty);
  });

  test('entend un champ que Flutter a retiré de la page entre-temps', () {
    // Le champ quitté, auquel l'extension rend le focus, est remplacé par un
    // neuf avant d'être rempli : l'ancien n'est plus dans la page.
    _champ('username')
      ..focus()
      ..remove()
      ..value = 'alice@exemple.fr'
      ..dispatchEvent(web.Event('input', web.EventInit(bubbles: true)));

    expect(identifiants, ['alice@exemple.fr']);
  });

  test('ignore les autres champs et se tait une fois arrêté', () {
    _remplirCommeUneExtension(_champ('one-time-code'), '123456');
    final champ = _champ('username')..focus();
    arreter();
    _remplirCommeUneExtension(champ, 'trop tard');

    expect(identifiants, isEmpty);
    expect(motsDePasse, isEmpty);
    expect(nouveaux, isEmpty);
  });
}
