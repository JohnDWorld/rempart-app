import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/core/utils/brouillon.dart';
import 'package:rempart_app/data/providers/brouillons.dart';
import 'package:rempart_app/data/services/brouillons.dart';

/// Changer de conversation effaçait le message commencé : on ne pouvait pas
/// répondre à un message plus urgent sans perdre ce qu'on écrivait.
///
/// Le dépôt est remplacé par un faux : les règles s'éprouvent sans fichier ni
/// appareil, et ce qu'il garde est exactement ce qu'un redémarrage relira.
class _DepotFactice implements DepotBrouillons {
  String? contenu;
  int ecritures = 0;

  @override
  Future<String?> lire() async => contenu;

  @override
  Future<void> ecrire(String contenu) async {
    this.contenu = contenu;
    ecritures++;
  }
}

void main() {
  const salon = '!salon:rempart.test';
  const autre = '!autre:rempart.test';

  late _DepotFactice depot;
  late Brouillons brouillons;

  setUp(() {
    depot = _DepotFactice();
    brouillons = Brouillons(depot);
  });

  test('le texte commencé est gardé, et remis tel quel', () async {
    brouillons.definir(salon, const Brouillon(texte: 'Bonjour, je voulais'));
    expect(brouillons.pour(salon)?.texte, 'Bonjour, je voulais');

    await brouillons.enregistrerMaintenant();

    // Fermeture puis réouverture de l'application : le dossier est relu.
    final apres = Brouillons(depot);
    await apres.charger();
    expect(apres.pour(salon)?.texte, 'Bonjour, je voulais');
  });

  test('le message cité voyage avec le brouillon', () async {
    brouillons.definir(
      salon,
      const Brouillon(texte: 'je suis d accord', reponseA: r'$cite'),
    );
    await brouillons.enregistrerMaintenant();

    final apres = Brouillons(depot);
    await apres.charger();
    expect(apres.pour(salon)?.reponseA, r'$cite');
  });

  test('un brouillon par conversation, sans mélange', () async {
    brouillons
      ..definir(salon, const Brouillon(texte: 'pour Alice'))
      ..definir(autre, const Brouillon(texte: 'pour Bruno', reponseA: r'$b'));
    await brouillons.enregistrerMaintenant();

    final apres = Brouillons(depot);
    await apres.charger();
    expect(apres.pour(salon)?.texte, 'pour Alice');
    expect(apres.pour(salon)?.reponseA, isNull);
    expect(apres.pour(autre)?.texte, 'pour Bruno');
    expect(apres.pour(autre)?.reponseA, r'$b');
  });

  test('le brouillon s efface à l envoi, et seulement le sien', () async {
    brouillons
      ..definir(salon, const Brouillon(texte: 'parti'))
      ..definir(autre, const Brouillon(texte: 'reste'))
      ..effacer(salon);
    expect(brouillons.pour(salon), isNull);
    expect(brouillons.pour(autre)?.texte, 'reste');

    await brouillons.enregistrerMaintenant();
    final apres = Brouillons(depot);
    await apres.charger();
    expect(apres.pour(salon), isNull);
    expect(apres.pour(autre)?.texte, 'reste');
  });

  test('vider le champ efface le brouillon', () async {
    brouillons
      ..definir(salon, const Brouillon(texte: 'presque envoyé'))
      // Ce que la barre de saisie rend quand on efface tout, espaces compris.
      ..definir(salon, const Brouillon(texte: '   '));
    expect(brouillons.pour(salon), isNull);

    await brouillons.enregistrerMaintenant();
    final apres = Brouillons(depot);
    await apres.charger();
    expect(apres.pour(salon), isNull);
  });

  test('un brouillon identique ne signale rien et ne réécrit rien', () async {
    brouillons.definir(salon, const Brouillon(texte: 'deux fois'));
    await brouillons.enregistrerMaintenant();
    final ecritures = depot.ecritures;

    var signaux = 0;
    void compter() => signaux++;
    brouillons.changements.addListener(compter);
    addTearDown(() => brouillons.changements.removeListener(compter));

    brouillons.definir(salon, const Brouillon(texte: 'deux fois'));
    await brouillons.enregistrerMaintenant();
    expect(signaux, 0);
    expect(depot.ecritures, ecritures);
  });

  test('la liste est prévenue dès que le brouillon change', () async {
    var signaux = 0;
    void compter() => signaux++;
    brouillons.changements.addListener(compter);
    addTearDown(() => brouillons.changements.removeListener(compter));

    brouillons.definir(salon, const Brouillon(texte: 'commencé'));
    expect(signaux, 1);
    brouillons.effacer(salon);
    expect(signaux, 2);
  });

  test('la déconnexion n en laisse aucun sur l appareil', () async {
    brouillons
      ..definir(salon, const Brouillon(texte: 'du compte précédent'))
      ..definir(autre, const Brouillon(texte: 'aussi'));
    await brouillons.vider();

    expect(brouillons.tous, isEmpty);
    expect(depot.contenu, isNot(contains('du compte précédent')));
    final apres = Brouillons(depot);
    await apres.charger();
    expect(apres.tous, isEmpty);
  });

  test('un dossier abîmé ne retient pas l ouverture', () async {
    depot.contenu = '{"version":1,"brouil';
    await brouillons.charger();
    expect(brouillons.tous, isEmpty);

    depot.contenu = '{"version":99,"brouillons":{"$salon":{"texte":"x"}}}';
    await brouillons.charger();
    expect(brouillons.tous, isEmpty);
  });

  testWidgets('la liste affiche le brouillon dès la frappe', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          brouillonsServiceProvider.overrideWithValue(brouillons),
        ],
        // `widgets.dart` et non `material.dart` : l'aperçu n'est qu'un texte,
        // et l'import de Material ajouterait un avertissement de dépréciation
        // de plus (voir CLAUDE.md, « Lints stricts »).
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Consumer(
            builder: (context, ref, child) {
              final brouillon =
                  ref.watch(brouillonsProvider.select((b) => b[salon]));
              return Text(
                brouillon == null
                    ? 'dernier message'
                    : '$prefixeBrouillon${brouillon.apercu}',
              );
            },
          ),
        ),
      ),
    );
    expect(find.text('dernier message'), findsOneWidget);

    // Le dossier vit hors du graphe Riverpod : sans son signal, la liste
    // garderait le dernier message jusqu'au prochain rafraîchissement.
    brouillons.definir(salon, const Brouillon(texte: 'Bonjour'));
    await tester.pump();
    expect(find.text('Brouillon : Bonjour'), findsOneWidget);

    brouillons.effacer(salon);
    await tester.pump();
    expect(find.text('dernier message'), findsOneWidget);

    // L'écriture est différée : sans cette attente, son minuteur survivrait
    // au test.
    await tester.pump(const Duration(seconds: 1));
  });

  group('aperçu dans la liste', () {
    test('« Brouillon : » précède le texte', () {
      expect(prefixeBrouillon, 'Brouillon : ');
      expect(const Brouillon(texte: 'Bonjour').apercu, 'Bonjour');
    });

    test('un brouillon de plusieurs lignes tient sur une ligne', () {
      expect(
        const Brouillon(texte: '  Bonjour,\n\nje voulais  te dire  ').apercu,
        'Bonjour, je voulais te dire',
      );
    });
  });
}
