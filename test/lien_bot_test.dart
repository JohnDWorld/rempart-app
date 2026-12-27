import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart' show Room;
import 'package:rempart_app/core/utils/nom_utilisateur.dart';
import 'package:rempart_app/data/models/profile.dart';
import 'package:rempart_app/data/models/user_bot.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/appairage_service.dart';
import 'package:rempart_app/data/services/bot_gateway_service.dart';
import 'package:rempart_app/data/services/matrix_service.dart';
import 'package:rempart_app/data/services/profile_service.dart';
import 'package:rempart_app/presentation/screens/profile/mon_code_screen.dart';
import 'package:rempart_app/presentation/widgets/common/code_qr.dart';
import 'package:rempart_app/presentation/widgets/common/proposer_bot.dart';

/// Le lien et le code QR d'un bot privé : reconnus comme tels, jamais pris
/// pour un code de connexion, et une fiche à confirmer avant toute création.
void main() {
  const id = '0123456789abcdef';
  const camille = '11111111-1111-1111-1111-111111111111';

  test('le lien se relit, et ne se confond avec aucun autre', () {
    expect(botDepuisLien(lienBot(id)), id);
    expect(AppairageService.lireCode(lienBot(id)), isNull);
    expect(AppairageService.estLienDeConnexion(lienBot(id)), isFalse);
    expect(nomDepuisLienContact(lienBot(id)), isNull);

    expect(botDepuisLien(lienContact('camille')), isNull);
    expect(botDepuisLien('http://app.rempart-messenger.fr/bot/$id'), isNull);
    expect(botDepuisLien('https://exemple.fr/bot/$id'), isNull);
    expect(
      botDepuisLien('https://app.rempart-messenger.fr/connecter/#id=a&s=b'),
      isNull,
    );
    // Un lien de bot abîmé reste un lien de bot : on le dira, sans rien créer.
    expect(botDepuisLien('https://app.rempart-messenger.fr/bot/'), '');
    expect(botDepuisLien('https://app.rempart-messenger.fr/bot/a/b'), '');
  });

  testWidgets('« Mon code QR » porte toujours le lien de contact', (t) async {
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          currentProfileProvider.overrideWith(
            (ref) async => (await _Profils().profilsParId([camille])).first,
          ),
        ],
        child: const MaterialApp(home: MonCodeScreen()),
      ),
    );
    await t.pumpAndSettle();
    expect(
      t.widget<CodeQr>(find.byType(CodeQr)).donnees,
      lienContact('camille'),
    );
    expect(find.text('@camille'), findsOneWidget);
    expect(find.text('Partager mon lien'), findsOneWidget);
  });

  Future<void> ouvrir(
    WidgetTester tester,
    String idDuLien, {
    required _Passerelle passerelle,
    required _Matrix matrix,
  }) async {
    final routeur = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Scaffold(
            body: FilledButton(
              onPressed: () => proposerBot(context, idDuLien),
              child: const Text('Lien'),
            ),
          ),
        ),
        GoRoute(
          path: '/chat/:id',
          builder: (context, state) =>
              Text('conversation ${state.pathParameters['id']}'),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          botGatewayServiceProvider.overrideWithValue(passerelle),
          profileServiceProvider.overrideWithValue(_Profils()),
          matrixServiceProvider.overrideWithValue(matrix),
          matrixClientProvider.overrideWithValue(null),
        ],
        child: MaterialApp.router(routerConfig: routeur),
      ),
    );
    await tester.tap(find.text('Lien'));
    await tester.pumpAndSettle();
  }

  testWidgets('la fiche dit le bot et son propriétaire, puis ouvre', (t) async {
    final matrix = _Matrix();
    await ouvrir(
      t,
      id,
      passerelle: _Passerelle(proprietaire: camille),
      matrix: matrix,
    );
    expect(find.text('Météo'), findsOneWidget);
    expect(find.text('Bot de Camille Durand'), findsOneWidget);
    expect(matrix.creations, 0);

    await t.tap(find.text('Écrire'));
    await t.pumpAndSettle();
    expect(find.text('conversation !neuve'), findsOneWidget);
    expect(matrix.creations, 1);
    await t.pump(const Duration(seconds: 4));
    expect(matrix.envois, ['/start']);
  });

  testWidgets('une conversation existante est reprise, sans /start', (t) async {
    final matrix = _Matrix(existe: true);
    await ouvrir(t, id, passerelle: _Passerelle(), matrix: matrix);
    expect(find.textContaining('Bot de'), findsNothing);
    await t.tap(find.text('Écrire'));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 4));
    expect(find.text('conversation !ancienne'), findsOneWidget);
    expect(matrix.envois, isEmpty);
  });

  testWidgets('un lien faux ou un bot supprimé : une phrase, rien créé',
      (t) async {
    final matrix = _Matrix();
    await ouvrir(t, 'abc', passerelle: _Passerelle(), matrix: matrix);
    expect(find.textContaining('aucun bot de Rempart'), findsOneWidget);
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();

    await ouvrir(t, id, passerelle: _Passerelle(statut: 404), matrix: matrix);
    expect(find.textContaining('aucun bot de Rempart'), findsOneWidget);
    expect(find.text('Écrire'), findsNothing);
    expect(matrix.creations, 0);
  });

  testWidgets('passerelle en panne : on le dit, sans accuser le lien',
      (t) async {
    final matrix = _Matrix();
    await ouvrir(t, id, passerelle: _Passerelle(statut: 500), matrix: matrix);
    expect(find.textContaining('Vérifiez la connexion'), findsOneWidget);
    expect(find.textContaining('aucun bot'), findsNothing);
    expect(matrix.creations, 0);
  });
}

class _Passerelle extends Fake implements BotGatewayService {
  _Passerelle({this.proprietaire, this.statut});

  final String? proprietaire;
  final int? statut;

  @override
  Future<({DirectoryBot bot, String? proprietaire})> botLien(
    String botId,
  ) async {
    if (statut != null) throw BotGatewayException(statut!, 'non');
    return (
      bot: const DirectoryBot(mxid: '@meteo_bot:x', name: 'Météo'),
      proprietaire: proprietaire,
    );
  }
}

class _Profils extends Fake implements ProfileService {
  @override
  Future<List<Profile>> profilsParId(List<String> ids) async => [
        for (final id in ids)
          Profile(
            id: id,
            username: 'camille',
            displayName: 'Camille Durand',
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
          ),
      ];
}

class _Matrix extends Fake implements MatrixService {
  _Matrix({this.existe = false});

  final bool existe;
  int creations = 0;
  final envois = <String>[];

  @override
  Future<Room?> trouverChatDirect(String userId) async =>
      existe ? _Salon() : null;

  @override
  Future<bool> saitDechiffrer(String mxid) async => false;

  @override
  Future<String> createDirectChat(String userId, {bool encrypted = true}) async {
    if (existe) return '!ancienne';
    creations++;
    return '!neuve';
  }

  @override
  Future<String?> sendTextMessage(String roomId, String message) async {
    envois.add(message);
    return null;
  }
}

// ignore: avoid_implementing_value_types
class _Salon extends Fake implements Room {}
