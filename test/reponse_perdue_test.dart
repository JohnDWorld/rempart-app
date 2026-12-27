import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rempart_app/core/utils/derivation_mot_de_passe.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/matrix_service.dart';
import 'package:rempart_app/presentation/screens/settings/changer_mot_de_passe_screen.dart';
import 'package:rempart_app/services/auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Le serveur accepte le nouveau mot de passe et sa réponse se perd : ramener
/// le coffre sur l'ancienne phrase l'enfermait derrière un mot de passe que le
/// compte ne connaît plus (REMPART-102).
class _Auth implements AuthService {
  _Auth(this.applique);

  /// Ce que dit le serveur après coup : pris, refusé, ou injoignable.
  final bool? applique;

  final gestes = <String>[];

  @override
  Future<void> awaitE2eSetup() async => gestes.add('attendre');

  @override
  String? consumePendingRecoveryKey() => null;

  @override
  Future<String?> verifierMotDePasse(String motDePasse) async => 'ancienne';

  @override
  Future<SecretsDuMotDePasse> deriver(String motDePasse, {String? email}) async =>
      const SecretsDuMotDePasse(connexion: 'derivee', coffre: 'nouvelle');

  @override
  Future<String?> motDePasseMatrix() async => 'mx';

  @override
  Future<UserResponse> enregistrerMotDePasse(SecretsDuMotDePasse secrets) =>
      throw AuthRetryableFetchException();

  @override
  Future<bool?> motDePasseApplique(SecretsDuMotDePasse secrets) async =>
      applique;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Matrix implements MatrixService {
  _Matrix({this.phrase = 'ancienne', this.gestes});

  final List<String>? gestes;

  /// Celle qui ouvre le coffre en ce moment.
  String phrase;

  @override
  Future<bool> coffreSOuvreAvec(String essai) async => essai == phrase;

  @override
  Future<String?> rechiffrerSsss(
    String ancienne,
    String nouvelle,
    String matrixPassword,
  ) async {
    gestes?.add('rechiffrer');
    if (ancienne != phrase) throw Exception("le coffre ne s'ouvre pas");
    phrase = nouvelle;
    return 'CLE $nouvelle';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _changer(WidgetTester tester, _Auth auth, _Matrix matrix) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authServiceProvider.overrideWithValue(auth),
        matrixServiceProvider.overrideWithValue(matrix),
      ],
      child: const MaterialApp(home: ChangerMotDePasseScreen()),
    ),
  );
  final champs = find.byType(TextField);
  await tester.enterText(champs.at(0), 'ancien-mot-1');
  await tester.enterText(champs.at(1), 'nouveau-mot-2');
  await tester.enterText(champs.at(2), 'nouveau-mot-2');
  final bouton = find.widgetWithText(FilledButton, 'Changer le mot de passe');
  await tester.ensureVisible(bouton);
  await tester.tap(bouton);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets("pris malgré l'erreur : le coffre reste sur le nouveau",
      (tester) async {
    final matrix = _Matrix();
    await _changer(tester, _Auth(true), matrix);

    expect(matrix.phrase, 'nouvelle');
    expect(find.text('Ta clé de récupération'), findsOneWidget);
  });

  testWidgets('serveur injoignable : on ne ramène rien, et on le dit',
      (tester) async {
    final matrix = _Matrix();
    await _changer(tester, _Auth(null), matrix);

    expect(matrix.phrase, 'nouvelle');
    expect(find.text('Ta clé de récupération'), findsOneWidget);
    expect(
      find.textContaining('même nouveau mot de passe'),
      findsOneWidget,
    );
  });

  testWidgets("refusé : le coffre revient à l'ancien", (tester) async {
    final matrix = _Matrix();
    await _changer(tester, _Auth(false), matrix);

    expect(matrix.phrase, 'ancienne');
  });

  testWidgets('la mise en place en cours finit avant de re-chiffrer',
      (tester) async {
    final auth = _Auth(true);
    await _changer(tester, auth, _Matrix(gestes: auth.gestes));

    expect(auth.gestes, ['attendre', 'rechiffrer']);
  });

  testWidgets('relancé après une coupure : une clé est bien montrée',
      (tester) async {
    final matrix = _Matrix(phrase: 'nouvelle');
    await _changer(tester, _Auth(true), matrix);

    expect(matrix.phrase, 'nouvelle');
    expect(find.text('Ta clé de récupération'), findsOneWidget);
  });
}
