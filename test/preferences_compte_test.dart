import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/preferences_compte.dart';

void main() {
  group('fusionnerPreferences', () {
    test("un choix fait d'un seul côté passe de l'autre", () {
      final r = fusionnerPreferences(
        local: {cleEmojiJaime: const ChoixDate('❤️', 0)},
        distant: {cleModeTheme: const ChoixDate('sombre', 0)},
      );
      expect(r.aPublier.keys, [cleEmojiJaime]);
      expect(r.aEcrire.keys, [cleModeTheme]);
    });

    test("le changement le plus récent l'emporte", () {
      final r = fusionnerPreferences(
        local: {
          cleEmojiJaime: const ChoixDate('❤️', 200),
          cleTailleTexte: const ChoixDate('grande', 100),
        },
        distant: {
          cleEmojiJaime: const ChoixDate('😂', 100),
          cleTailleTexte: const ChoixDate('petite', 300),
        },
      );
      expect(r.aPublier[cleEmojiJaime]!.valeur, '❤️');
      expect(r.aEcrire[cleTailleTexte]!.valeur, 'petite');
      expect(r.aEcrire.containsKey(cleEmojiJaime), isFalse);
      expect(r.aPublier.containsKey(cleTailleTexte), isFalse);
    });

    test("un choix d'avant la mise à jour ne bat pas un changement daté", () {
      final r = fusionnerPreferences(
        local: {cleModeTheme: const ChoixDate('clair', 0)},
        distant: {cleModeTheme: const ChoixDate('sombre', 5)},
      );
      expect(r.aEcrire[cleModeTheme]!.valeur, 'sombre');
      expect(r.aPublier, isEmpty);
    });

    test("deux choix d'avant la mise à jour : le serveur l'emporte", () {
      // Le premier appareil lancé sur la nouvelle version a publié le sien.
      final r = fusionnerPreferences(
        local: {cleEmojiJaime: const ChoixDate('👍', 0)},
        distant: {cleEmojiJaime: const ChoixDate('❤️', 0)},
      );
      expect(r.aEcrire[cleEmojiJaime]!.valeur, '❤️');
      expect(r.aPublier, isEmpty);
    });

    test("deux listes d'archives d'avant la mise à jour sont réunies", () {
      final r = fusionnerPreferences(
        local: {
          cleArchives: const ChoixDate(['!a:s', '!b:s'], 0),
        },
        distant: {
          cleArchives: const ChoixDate(['!b:s', '!c:s'], 0),
        },
      );
      expect(
        (r.aEcrire[cleArchives]!.valeur as List).toSet(),
        {'!a:s', '!b:s', '!c:s'},
      );
      expect(
        (r.aPublier[cleArchives]!.valeur as List).toSet(),
        {'!a:s', '!b:s', '!c:s'},
      );
    });

    test('les archives datées suivent la règle commune', () {
      // Une conversation désarchivée ailleurs ne doit pas revenir aux archives.
      final r = fusionnerPreferences(
        local: {cleArchives: const ChoixDate(['!a:s', '!b:s'], 0)},
        distant: {cleArchives: const ChoixDate(['!a:s'], 50)},
      );
      expect(r.aEcrire[cleArchives]!.valeur, ['!a:s']);
      expect(r.aPublier, isEmpty);
    });

    test("rien à faire quand les deux côtés sont d'accord", () {
      final r = fusionnerPreferences(
        local: {
          cleStatutPresence: const ChoixDate('invisible', 7),
          cleArchives: const ChoixDate(['!b:s', '!a:s'], 7),
        },
        distant: {
          cleStatutPresence: const ChoixDate('invisible', 7),
          cleArchives: const ChoixDate(['!a:s', '!b:s'], 7),
        },
      );
      expect(r.aEcrire, isEmpty);
      expect(r.aPublier, isEmpty);
    });

    test('même valeur à égalité de date : rien ne repart', () {
      final r = fusionnerPreferences(
        local: {cleModeTheme: const ChoixDate('sombre', 0)},
        distant: {cleModeTheme: const ChoixDate('sombre', 0)},
      );
      expect(r.aEcrire, isEmpty);
      expect(r.aPublier, isEmpty);
    });
  });

  group('lirePreferencesDistantes', () {
    test('reprend les entrées valides', () {
      final distant = lirePreferencesDistantes({
        cleEmojiJaime: {'valeur': '❤️', 'le': 12},
        cleModeTheme: {'valeur': 'sombre', 'le': 0},
        cleTailleTexte: {'valeur': 'tresGrande', 'le': 3},
        cleStatutPresence: {'valeur': 'absent', 'le': 4},
        cleArchives: {
          'valeur': ['!x:rempart-messenger.fr'],
          'le': 5,
        },
      });
      expect(distant.length, 5);
      expect(distant[cleArchives]!.valeur, ['!x:rempart-messenger.fr']);
      expect(distant[cleEmojiJaime]!.le, 12);
    });

    test("ignore ce que l'application n'aurait pas pu écrire", () {
      final distant = lirePreferencesDistantes({
        cleEmojiJaime: {'valeur': '❌', 'le': 1},
        cleModeTheme: {'valeur': 'rose', 'le': 1},
        cleTailleTexte: {'valeur': 'normale'},
        cleStatutPresence: {'valeur': 'absent', 'le': -3},
        cleArchives: {
          'valeur': ['pas-un-salon'],
          'le': 1,
        },
        'cle_inconnue': {'valeur': 'x', 'le': 1},
      });
      expect(distant, isEmpty);
    });

    test('un texte démesuré ne passe pas pour un emoji', () {
      final distant = lirePreferencesDistantes({
        cleEmojiJaime: {'valeur': 'a' * 500, 'le': 1},
      });
      expect(distant, isEmpty);
    });

    test('une entrée illisible côté serveur est remplacée par le choix local',
        () {
      final r = fusionnerPreferences(
        local: {cleModeTheme: const ChoixDate('clair', 0)},
        distant: lirePreferencesDistantes({cleModeTheme: 'pas une carte'}),
      );
      expect(r.aPublier[cleModeTheme]!.valeur, 'clair');
    });
  });

  test('ChoixDate.versJson relit par lirePreferencesDistantes', () {
    const choix = ChoixDate(['!a:s'], 42);
    final relu = lirePreferencesDistantes({cleArchives: choix.versJson()});
    expect(relu[cleArchives]!.le, 42);
    expect(relu[cleArchives]!.memeValeur(choix), isTrue);
  });
}
