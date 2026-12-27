import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rempart_app/core/utils/nom_utilisateur.dart';
import 'package:rempart_app/data/models/profile.dart';
import 'package:rempart_app/data/models/user_bot.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/bot_gateway_service.dart';
import 'package:rempart_app/data/services/profile_service.dart';
import 'package:rempart_app/presentation/screens/bots/acces_bot_screen.dart';
import 'package:rempart_app/presentation/screens/bots/my_bots_screen.dart';
import 'package:rempart_app/presentation/widgets/common/code_qr.dart';

/// « Qui peut écrire à ce bot » : le choix, les personnes, et les états vide,
/// en cours et erreur. Un bot qui n'est pas à soi ne montre pas le réglage.
void main() {
  const lea = '11111111-1111-1111-1111-111111111111';

  UserBot bot({String? acces = 'choisis', List<String> invites = const []}) =>
      UserBot(
        botId: 'b1',
        mxid: '@meteo_bot:x',
        name: 'Météo',
        acces: acces,
        invites: invites,
      );

  Future<void> ouvrir(WidgetTester tester, _Passerelle passerelle) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          botGatewayServiceProvider.overrideWithValue(passerelle),
          profileServiceProvider.overrideWithValue(_Profils()),
          profileSearchProvider.overrideWith(
            (ref, query) async => [_profil(lea, 'Léa Martin', 'lea')],
          ),
        ],
        child: const MaterialApp(home: AccesBotScreen(botId: 'b1')),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('personne choisie : on le dit, et on peut ajouter', (t) async {
    final passerelle = _Passerelle(bot());
    await ouvrir(t, passerelle);
    expect(find.textContaining('vous seul'), findsOneWidget);
    expect(find.text('Ajouter une personne'), findsOneWidget);

    await t.tap(find.text('Ajouter une personne'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '@lea');
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    await t.tap(find.text('Léa Martin'));
    await t.pumpAndSettle();

    expect(passerelle.envois, ['null [$lea]']);
    expect(find.text('Léa Martin'), findsOneWidget);
    expect(find.byTooltip('Retirer Léa Martin'), findsOneWidget);
  });

  testWidgets('retirer une personne', (t) async {
    final passerelle = _Passerelle(bot(invites: [lea]));
    await ouvrir(t, passerelle);
    await t.tap(find.byTooltip('Retirer Léa Martin'));
    await t.pumpAndSettle();
    expect(passerelle.envois, ['null []']);
    expect(find.text('Léa Martin'), findsNothing);
  });

  testWidgets('tout le monde : ni liste ni bouton d’ajout', (t) async {
    final passerelle = _Passerelle(bot());
    await ouvrir(t, passerelle);
    await t.tap(find.text('Tout le monde'));
    await t.pumpAndSettle();
    expect(passerelle.envois, ['tous null']);
    expect(find.text('Ajouter une personne'), findsNothing);
  });

  testWidgets('un refus remet l’ancien choix et le dit', (t) async {
    final passerelle = _Passerelle(bot())..refuse = true;
    await ouvrir(t, passerelle);
    await t.tap(find.text('Tout le monde'));
    await t.pumpAndSettle();
    expect(find.textContaining('Réglage non enregistré'), findsOneWidget);
    expect(find.text('Ajouter une personne'), findsOneWidget);
  });

  testWidgets('passerelle injoignable : erreur et « Réessayer »', (t) async {
    final passerelle = _Passerelle(bot())..injoignable = true;
    await ouvrir(t, passerelle);
    expect(find.text('Réessayer'), findsOneWidget);
    expect(find.text('Tout le monde'), findsNothing);

    passerelle.injoignable = false;
    await t.tap(find.text('Réessayer'));
    await t.pumpAndSettle();
    expect(find.text('Tout le monde'), findsOneWidget);
  });

  testWidgets('un bot qui n’est pas à soi ne montre pas le réglage', (t) async {
    await ouvrir(t, _Passerelle(null));
    expect(find.text('Tout le monde'), findsNothing);
    expect(find.textContaining('n’est pas disponible'), findsOneWidget);
  });
  testWidgets('partager : le code porte le lien du bot, sans droit', (t) async {
    await ouvrir(t, _Passerelle(bot()));
    await t.tap(find.text('Lien et code QR'));
    await t.pumpAndSettle();
    final code = t.widget<CodeQr>(find.byType(CodeQr));
    expect(code.donnees, lienBot('b1'));
    expect(find.textContaining('personnes de votre liste'), findsOneWidget);
    expect(find.text('Partager le lien'), findsOneWidget);
  });

  Future<void> menu(WidgetTester tester, _Passerelle passerelle) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [botGatewayServiceProvider.overrideWithValue(passerelle)],
        child: const MaterialApp(home: MyBotsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byWidgetPredicate((w) => w is PopupMenuButton));
    await tester.pumpAndSettle();
  }

  testWidgets('« Mes bots » propose le réglage', (t) async {
    await menu(t, _Passerelle(bot()));
    expect(find.text('Qui peut lui écrire'), findsOneWidget);
  });

  testWidgets('pas de réglage pour un bot qui n’en a pas', (t) async {
    await menu(t, _Passerelle(bot(acces: null)));
    expect(find.text('Qui peut lui écrire'), findsNothing);
  });

  testWidgets('publier dit d’abord que cela ouvre à tous', (t) async {
    final passerelle = _Passerelle(bot());
    await menu(t, passerelle);
    await t.tap(find.text('Rendre public'));
    await t.pumpAndSettle();
    expect(find.textContaining('tout le monde pourra lui écrire'),
        findsOneWidget);
    await t.tap(find.text('Annuler'));
    await t.pumpAndSettle();
    expect(passerelle.envois, isEmpty);

    await t.tap(find.byWidgetPredicate((w) => w is PopupMenuButton));
    await t.pumpAndSettle();
    await t.tap(find.text('Rendre public'));
    await t.pumpAndSettle();
    await t.tap(find.text('Publier'));
    await t.pumpAndSettle();
    expect(passerelle.envois, ['public true']);
  });
}

Profile _profil(String id, String nom, String username) => Profile(
      id: id,
      username: username,
      displayName: nom,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

class _Passerelle extends Fake implements BotGatewayService {
  _Passerelle(this.bot);

  UserBot? bot;
  bool injoignable = false;
  bool refuse = false;
  final envois = <String>[];

  @override
  Future<MyBotsList> myBots() async {
    if (injoignable) throw Exception('injoignable');
    return MyBotsList(bots: [?bot]);
  }

  @override
  Future<UserBot> setBotConfig(
    String botId, {
    String? name,
    String? description,
    List<Object?>? commands,
    String? acces,
    List<String>? invites,
  }) async {
    if (refuse) throw Exception('refus');
    envois.add('$acces $invites');
    final avant = bot!;
    return bot = UserBot(
      botId: avant.botId,
      mxid: avant.mxid,
      name: avant.name,
      acces: acces ?? avant.acces,
      invites: invites ?? avant.invites,
    );
  }

  @override
  Future<void> setBotVisibility(String botId, {required bool isPublic}) async {
    envois.add('public $isPublic');
  }
}

class _Profils extends Fake implements ProfileService {
  @override
  Future<List<Profile>> profilsParId(List<String> ids) async =>
      [for (final id in ids) _profil(id, 'Léa Martin', 'lea')];
}
