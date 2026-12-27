import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/matrix_service.dart';
import 'package:rempart_app/presentation/screens/settings/coffre_screen.dart';
import 'package:rempart_app/services/auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

/// Un coffre jamais monté, ou une clé de récupération jamais montrée, doivent
/// se voir et se reprendre sans rien effacer (REMPART-102).
class _Auth implements AuthService {
  final appels = <String>[];
  String? cle = 'EsTc CLE DE RECUPERATION';
  Exception? panne;

  Future<bool> _faire(String quoi, String motDePasse) async {
    if (panne != null) throw panne!;
    appels.add('$quoi $motDePasse');
    return motDePasse == 'le-bon';
  }

  @override
  Future<bool> mettreEnPlaceLeCoffre(String motDePasse) =>
      _faire('mettre', motDePasse);

  @override
  Future<bool> nouvelleCleDeRecuperation(String motDePasse) =>
      _faire('nouvelle', motDePasse);

  @override
  String? consumePendingRecoveryKey() => cle;

  bool enCours = false;

  @override
  bool get miseEnPlaceDuCoffreEnCours => enCours;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Matrix implements MatrixService {
  @override
  Future<bool> coffreSOuvreAvec(String phrase) async => phrase == 'bonne-cle';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _ouvrir(
  WidgetTester tester, {
  required bool? pret,
  required _Auth auth,
  Widget ecran = const CoffreScreen(),
  Stream<int>? syncs,
  bool aNoter = false,
}) =>
    tester.pumpWidget(
      ProviderScope(
        overrides: [
          coffrePretProvider.overrideWithValue(pret),
          cleANoterProvider.overrideWith((ref) async => aNoter),
          syncTickProvider.overrideWith((ref) => syncs ?? Stream.value(0)),
          authServiceProvider.overrideWithValue(auth),
          matrixServiceProvider.overrideWithValue(_Matrix()),
        ],
        child: MaterialApp(home: ecran),
      ),
    );

Future<void> _saisirEtToucher(
  WidgetTester tester,
  String champ,
  String texte,
  String bouton,
) async {
  await tester.enterText(find.widgetWithText(TextField, champ), texte);
  await tester.tap(find.text(bouton));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('coffre pas prêt : il se met en place avec le mot de passe',
      (tester) async {
    final auth = _Auth();
    await _ouvrir(tester, pret: false, auth: auth);
    expect(find.text("Votre coffre de clés n'est pas prêt"), findsOneWidget);

    await _saisirEtToucher(
      tester,
      'Mot de passe',
      'le-bon',
      'Mettre en place le coffre',
    );

    expect(auth.appels, ['mettre le-bon']);
    expect(find.text('Ta clé de récupération'), findsOneWidget);
  });

  testWidgets("mot de passe faux : rien ne se monte, et c'est dit",
      (tester) async {
    final auth = _Auth();
    await _ouvrir(tester, pret: false, auth: auth);

    await _saisirEtToucher(
      tester,
      'Mot de passe',
      'faux',
      'Mettre en place le coffre',
    );

    expect(find.text('Mot de passe incorrect'), findsOneWidget);
    expect(find.text('Ta clé de récupération'), findsNothing);
  });

  testWidgets("messagerie injoignable : rien n'est effacé, on peut reprendre",
      (tester) async {
    final auth = _Auth()..panne = Exception('coupée');
    await _ouvrir(tester, pret: false, auth: auth);

    await _saisirEtToucher(
      tester,
      'Mot de passe',
      'le-bon',
      'Mettre en place le coffre',
    );

    expect(find.textContaining("Rien n'a été effacé"), findsOneWidget);
    expect(find.text('Mettre en place le coffre'), findsOneWidget);
  });

  testWidgets("trop d'essais : ni « incorrect » ni « connexion »",
      (tester) async {
    final auth = _Auth()..panne = const AuthException('x', statusCode: '429');
    await _ouvrir(tester, pret: false, auth: auth);

    await _saisirEtToucher(
      tester,
      'Mot de passe',
      'le-bon',
      'Mettre en place le coffre',
    );

    expect(
      find.text('Trop de tentatives. Réessayez plus tard.'),
      findsOneWidget,
    );
  });

  testWidgets('coffre prêt : la clé de récupération se vérifie',
      (tester) async {
    await _ouvrir(tester, pret: true, auth: _Auth());
    expect(find.text('Votre coffre de clés est prêt'), findsOneWidget);

    await _saisirEtToucher(
      tester,
      'Clé de récupération',
      'mauvaise',
      'Vérifier ma clé',
    );
    expect(find.text("Cette clé n'ouvre pas votre coffre"), findsOneWidget);

    await _saisirEtToucher(
      tester,
      'Clé de récupération',
      'bonne-cle',
      'Vérifier ma clé',
    );
    expect(find.text('Cette clé ouvre votre coffre'), findsOneWidget);
  });

  testWidgets('coffre prêt : une nouvelle clé se demande', (tester) async {
    final auth = _Auth();
    await _ouvrir(tester, pret: true, auth: auth);

    await _saisirEtToucher(
      tester,
      'Mot de passe',
      'le-bon',
      'Créer une nouvelle clé',
    );

    expect(auth.appels, ['nouvelle le-bon']);
    expect(find.text('Ta clé de récupération'), findsOneWidget);
  });

  testWidgets('coffre prêt mais clé jamais notée : le bandeau le dit',
      (tester) async {
    await _ouvrir(
      tester,
      pret: true,
      auth: _Auth(),
      aNoter: true,
      ecran: const Scaffold(body: BandeauCoffre()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Clé de récupération pas notée'), findsOneWidget);
  });

  testWidgets('le bandeau paraît quand la mise en place finit sans aboutir',
      (tester) async {
    final auth = _Auth()..enCours = true;
    final syncs = StreamController<int>();
    addTearDown(() => unawaited(syncs.close()));
    await _ouvrir(
      tester,
      pret: false,
      auth: auth,
      syncs: syncs.stream,
      ecran: const Scaffold(body: BandeauCoffre()),
    );
    expect(find.text('Coffre des clés pas prêt'), findsNothing);

    auth.enCours = false;
    syncs.add(1);
    await tester.pumpAndSettle();

    expect(find.text('Coffre des clés pas prêt'), findsOneWidget);
  });

  testWidgets("le bandeau ne paraît que si le coffre n'est pas prêt",
      (tester) async {
    for (final (pret, attendu) in [
      (false, findsOneWidget),
      (true, findsNothing),
      (null, findsNothing),
    ]) {
      await _ouvrir(
        tester,
        pret: pret,
        auth: _Auth(),
        ecran: const Scaffold(body: BandeauCoffre()),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Coffre des clés pas prêt'), attendu);
    }
  });
}
