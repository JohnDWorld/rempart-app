import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rempart_app/app/router.dart';
import 'package:rempart_app/core/utils/derivation_mot_de_passe.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/matrix_service.dart';
import 'package:rempart_app/presentation/screens/auth/reinitialiser_mot_de_passe_screen.dart';
import 'package:rempart_app/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Le lien du courriel ouvre une session : l'écran de démarrage, une fois prêt,
/// envoyait sur la liste et le mot de passe n'était jamais demandé
/// (REMPART-124). L'écran reste tant que la personne n'a ni fini ni renoncé.
User _compte(String id) => User(
      id: id,
      appMetadata: const {},
      userMetadata: const {},
      aud: 'authenticated',
      createdAt: '2026-01-01',
    );

Session _session(String id) =>
    Session(accessToken: 'jeton', tokenType: 'bearer', user: _compte(id));

class _Auth implements AuthService {
  bool connecte = true;
  String? repris;

  @override
  User? get currentUser => _compte('id');

  @override
  Future<void> reprendreSession(Session session) async =>
      repris = session.user.id;

  @override
  Future<SecretsDuMotDePasse> deriver(String motDePasse, {String? email}) async =>
      const SecretsDuMotDePasse(connexion: 'derivee', coffre: 'nouvelle');

  @override
  Future<UserResponse> enregistrerMotDePasse(
    SecretsDuMotDePasse secrets,
  ) async =>
      UserResponse.fromJson(const {});

  @override
  Future<void> ensureMatrixSession(User user) async {}

  @override
  Future<void> awaitE2eSetup() async {}

  @override
  Future<String?> motDePasseMatrix() async => 'mx';

  @override
  Future<void> signOut() async => connecte = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Matrix implements MatrixService {
  @override
  Future<String?> rouvrirSsssAvec(
    String cle,
    String nouvellePhrase,
    String matrixPassword,
  ) async =>
      null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Le lien vient d'arriver : l'écran est demandé, comme par `main`.
Future<GoRouter> _lienRecu(WidgetTester tester, _Auth auth) async {
  reinitialisationEnAttente = true;
  final routeur = GoRouter(
    initialLocation: '/reinitialiser',
    redirect: (_, etat) =>
        redirection(etat.matchedLocation, connecte: auth.connecte),
    routes: [
      GoRoute(
        path: '/reinitialiser',
        builder: (_, _) => const ReinitialiserMotDePasseScreen(),
      ),
      for (final page in ['home', 'login'])
        GoRoute(
          path: '/$page',
          builder: (_, _) => Scaffold(body: Text('page $page')),
        ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authServiceProvider.overrideWithValue(auth),
        matrixServiceProvider.overrideWithValue(_Matrix()),
      ],
      child: MaterialApp.router(routerConfig: routeur),
    ),
  );
  await tester.pumpAndSettle();
  return routeur;
}

Future<void> _toucher(WidgetTester tester, String libelle) async {
  final cible = find.text(libelle);
  await tester.ensureVisible(cible);
  await tester.pumpAndSettle();
  await tester.tap(cible);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    reinitialisationEnAttente = false;
    sessionAvantLien = null;
  });

  // Une personne déjà connectée ne perd rien en renonçant : `signOut` efface
  // la messagerie de l'appareil, les brouillons et les envois en attente.
  testWidgets('déjà connectée : « Annuler » ramène à la liste sans déconnecter',
      (tester) async {
    sessionAvantLien = _session('id');
    final auth = _Auth();
    await _lienRecu(tester, auth);

    expect(find.text('Revenir à la connexion'), findsNothing);
    await _toucher(tester, 'Annuler');

    expect(find.text('page home'), findsOneWidget);
    expect(auth.connecte, isTrue);
    expect(auth.repris, 'id');
  });

  testWidgets("lien d'un autre compte : rien à valider, et le sien est rendu",
      (tester) async {
    sessionAvantLien = _session('autre');
    final auth = _Auth();
    await _lienRecu(tester, auth);

    expect(find.text('Valider'), findsNothing);
    expect(find.textContaining('un autre compte'), findsOneWidget);
    // Rendue dès l'arrivée, avant tout geste.
    expect(auth.repris, 'autre');
    auth.repris = null;
    await _toucher(tester, 'Annuler');

    expect(auth.repris, 'autre');
    expect(auth.connecte, isTrue);
    expect(find.text('page home'), findsOneWidget);
  });

  test("la session d'avant n'est notée qu'à l'arrivée d'un lien", () {
    final avant = _session('avant');
    final lien = Uri.parse('fr.rempart-messenger.app://reset-callback?code=x');

    expect(lienDAuthentification(Uri.parse('https://e.fr/contact/a'), avant),
        isFalse);
    expect(sessionAvantLien, isNull);
    expect(lienDAuthentification(lien, avant), isTrue);
    expect(sessionAvantLien, avant);
    // Un second lien pendant que l'écran est là ne l'écrase pas.
    reinitialisationEnAttente = true;
    lienDAuthentification(lien, _session('celle-du-lien'));
    expect(sessionAvantLien, avant);
  });

  testWidgets("l'écran de démarrage qui finit après le lien ne le chasse pas",
      (tester) async {
    final routeur = await _lienRecu(tester, _Auth());

    routeur.go('/home');
    await tester.pumpAndSettle();

    expect(find.byType(ReinitialiserMotDePasseScreen), findsOneWidget);
  });

  testWidgets('renoncer déconnecte et ramène à la connexion', (tester) async {
    final auth = _Auth();
    await _lienRecu(tester, auth);

    await _toucher(tester, 'Revenir à la connexion');

    expect(auth.connecte, isFalse);
    expect(find.text('page login'), findsOneWidget);
  });

  testWidgets('une fois fini, la liste', (tester) async {
    await _lienRecu(tester, _Auth());
    final champs = find.byType(TextField);
    await tester.enterText(champs.at(0), 'nouveau-mot-2');
    await tester.enterText(champs.at(1), 'nouveau-mot-2');
    await tester.enterText(champs.at(2), 'EsTc cle');

    await _toucher(tester, 'Valider');

    expect(find.text('page home'), findsOneWidget);
  });

  // Sur le web, un lien refusé revient avec `#error=…`, que le routeur lit
  // comme une adresse de page : « Page non trouvée » et l'erreur en anglais.
  testWidgets('un lien refusé sur le web ne finit pas sur une page inconnue',
      (tester) async {
    final routeur = GoRouter(
      initialLocation: '/error=access_denied&error_code=otp_expired',
      redirect: (_, etat) =>
          redirection(etat.matchedLocation, connecte: true),
      errorBuilder: (_, _) => const Text('page inconnue'),
      routes: [
        for (final page in ['', 'home'])
          GoRoute(path: '/$page', builder: (_, _) => Text('page $page')),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: routeur));
    await tester.pumpAndSettle();

    expect(find.text('page '), findsOneWidget);
  });

  test('un démarrage sans lien mène où l’on va', () {
    expect(redirection('/home', connecte: true), isNull);
    expect(redirection('/', connecte: true), isNull);
  });

  test('déconnecté entre-temps, personne n’est retenu', () {
    reinitialisationEnAttente = true;
    expect(redirection('/login', connecte: false), isNull);
    expect(reinitialisationEnAttente, isFalse);
  });
}
