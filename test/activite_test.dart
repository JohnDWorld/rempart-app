import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/core/utils/activite.dart';
import 'package:rempart_app/core/utils/avatar_anime.dart';
import 'package:rempart_app/presentation/widgets/chat/indicateur_activite.dart';

void main() {
  final maintenant = DateTime(2026, 11, 24, 12);
  const salon = '!salon:serveur';

  ToDeviceEvent signal({
    String sender = '@lea:serveur',
    String type = typeSignalEnregistrement,
    String room = salon,
    bool actif = true,
    Duration age = Duration.zero,
  }) =>
      ToDeviceEvent(
        sender: UserId(sender),
        type: type,
        content: contenuSignalEnregistrement(
          room,
          actif: actif,
          maintenant: maintenant.subtract(age),
        ),
      );

  bool? etat(ToDeviceEvent e) => etatSignalEnregistrement(
        e,
        roomId: salon,
        moi: '@moi:serveur',
        maintenant: maintenant,
      );

  group('signal « enregistre un vocal »', () {
    test('début et fin se lisent', () {
      expect(etat(signal()), isTrue);
      expect(etat(signal(actif: false)), isFalse);
    });

    test('un autre salon, un autre type ou soi-même ne comptent pas', () {
      expect(etat(signal(room: '!autre:serveur')), isNull);
      expect(etat(signal(type: 'm.dummy')), isNull);
      expect(etat(signal(sender: '@moi:serveur')), isNull);
    });

    test('un signal rejoué en retard est écarté', () {
      expect(etat(signal(age: const Duration(seconds: 20))), isTrue);
      expect(etat(signal(age: const Duration(minutes: 5))), isNull);
    });

    test('un contenu mal formé est écarté sans lever', () {
      final e = ToDeviceEvent(
        sender: UserId('@lea:serveur'),
        type: typeSignalEnregistrement,
        content: {'room_id': salon, 'actif': 'oui'},
      );
      expect(etat(e), isNull);
    });
  });

  group('libellé de l’en-tête', () {
    test('en tête-à-tête, personne n’est nommé', () {
      expect(
        libelleActivite(direct: true, noms: ['Léa'], enregistre: false),
        "en train d'écrire...",
      );
      expect(
        libelleActivite(direct: true, noms: ['Léa'], enregistre: true),
        'enregistre un vocal...',
      );
    });

    test('dans un groupe, les noms puis le nombre', () {
      expect(
        libelleActivite(direct: false, noms: ['Léa'], enregistre: true),
        'Léa enregistre un vocal...',
      );
      expect(
        libelleActivite(
            direct: false, noms: ['Léa', 'Inès'], enregistre: false),
        'Léa et Inès écrivent...',
      );
      expect(
        libelleActivite(direct: false, noms: ['a', 'b', 'c'], enregistre: true),
        'plusieurs personnes enregistrent un vocal...',
      );
    });
  });

  group('bulle animée', () {
    Widget bulle({required bool enregistre, required bool reduit}) =>
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduit),
            child: Scaffold(
              body: IndicateurActivite(
                enregistre: enregistre,
                libelle: 'Léa écrit...',
              ),
            ),
          ),
        );

    testWidgets('un micro pendant un vocal, des points sinon', (t) async {
      await t.pumpWidget(bulle(enregistre: true, reduit: false));
      expect(find.byIcon(Icons.mic_rounded), findsOneWidget);
      await t.pumpWidget(bulle(enregistre: false, reduit: false));
      expect(find.byIcon(Icons.mic_rounded), findsNothing);
      expect(find.bySemanticsLabel('Léa écrit...'), findsOneWidget);
    });

    testWidgets('mouvement réduit : plus rien ne bouge', (t) async {
      await t.pumpWidget(bulle(enregistre: true, reduit: true));
      // Une animation qui tourne encore ferait échouer l'attente.
      await t.pumpAndSettle();
      expect(t.hasRunningAnimations, isFalse);
    });
  });

  group("signal « ce que fait l'agent »", () {
    ToDeviceEvent activite({
      String sender = '@kvasir:serveur',
      String type = typeSignalActivite,
      Map<String, Object?> contenu = const {},
      Duration age = Duration.zero,
    }) =>
        ToDeviceEvent(
          sender: UserId(sender),
          type: type,
          content: {
            'room_id': salon,
            'etat': 'travaille',
            'libelle': '  🔎 Cherche sur le web ',
            'ts': maintenant.subtract(age).millisecondsSinceEpoch,
            ...contenu,
          },
        );

    ActiviteAgent? lire(ToDeviceEvent e) => lireSignalActivite(
          e,
          roomId: salon,
          moi: '@moi:serveur',
          maintenant: maintenant,
        );

    test('le contenu du greffon du village se lit', () {
      final a = lire(activite())!;
      expect(a.etat, BoucleAvatar.travaille);
      expect(a.libelle, '🔎 Cherche sur le web');
      expect(a.ts, maintenant);
      expect(lire(activite(contenu: {'libelle': null}))!.libelle, '');
      expect(lire(activite(contenu: {'libelle': 3}))!.libelle, '');
    });

    test('ce qui ne compte pas est écarté', () {
      expect(lire(activite(type: typeSignalEnregistrement)), isNull);
      expect(lire(activite(sender: '@moi:serveur')), isNull);
      expect(lire(activite(contenu: {'room_id': '!autre:serveur'})), isNull);
      expect(lire(activite(contenu: {'etat': 'dort'})), isNull);
      expect(lire(activite(contenu: {'ts': '12'})), isNull);
      expect(lire(activite(age: const Duration(seconds: 31))), isNull);
      expect(lire(activite(age: const Duration(seconds: 29))), isNotNull);
    });

    test("le plus récent l'emporte, « repos » éteint", () {
      ActiviteAgent a(BoucleAvatar etat, int secondes) =>
          (etat: etat, libelle: '', ts: maintenant.add(Duration(seconds: secondes)));
      final suivi = ActivitesDuSalon();
      expect(suivi.recevoir('@k', a(BoucleAvatar.reflechit, 0)), isTrue);
      expect(suivi.recevoir('@k', a(BoucleAvatar.travaille, 15)), isTrue);
      // Rejoué plus vieux, ou le même : rien ne change.
      expect(suivi.recevoir('@k', a(BoucleAvatar.reflechit, 5)), isFalse);
      expect(suivi.recevoir('@k', a(BoucleAvatar.reflechit, 15)), isFalse);
      expect(suivi.vivantes['@k']!.etat, BoucleAvatar.travaille);
      expect(suivi.recevoir('@k', a(BoucleAvatar.repos, 30)), isTrue);
      expect(suivi.vivantes, isEmpty);
      // Un « travaille » rejoué d'avant le repos ne ranime pas l'agent.
      expect(suivi.recevoir('@k', a(BoucleAvatar.travaille, 20)), isFalse);
      expect(suivi.recevoir('@k', a(BoucleAvatar.repos, 45)), isFalse);
      expect(suivi.recevoir('@k', a(BoucleAvatar.parle, 60)), isTrue);
      expect(suivi.eteindre('@k'), isTrue);
      expect(suivi.eteindre('@k'), isFalse);
    });

    test("l'en-tête dit le libellé, sinon l'état", () {
      ActiviteAgent a(BoucleAvatar etat, [String libelle = '']) =>
          (etat: etat, libelle: libelle, ts: maintenant);
      expect(libelleActiviteAgent(a(BoucleAvatar.travaille, 'Lit tes notes')),
          'Lit tes notes');
      expect(libelleActiviteAgent(a(BoucleAvatar.reflechit)), 'Réfléchit…');
      expect(libelleActiviteAgent(a(BoucleAvatar.travaille)), 'Travaille…');
      expect(libelleActiviteAgent(a(BoucleAvatar.parle)), 'Écrit…');
    });

    test('dans un groupe, chaque agent par son nom, puis qui écrit', () {
      ActiviteAgent a(BoucleAvatar etat, [String libelle = '']) =>
          (etat: etat, libelle: libelle, ts: maintenant);
      final kvasir = (
        nom: 'Kvasir',
        activite: a(BoucleAvatar.travaille, '🔎 Cherche sur le web'),
      );
      expect(
        libelleActiviteGroupe(agents: [kvasir], autres: const []),
        'Kvasir : 🔎 Cherche sur le web',
      );
      expect(
        libelleActiviteGroupe(
          agents: [kvasir, (nom: 'Heimdall', activite: a(BoucleAvatar.reflechit))],
          autres: const ['Léa'],
        ),
        'Kvasir : 🔎 Cherche sur le web · Heimdall : Réfléchit… · Léa écrit...',
      );
    });
  });
}
