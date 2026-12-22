import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/core/utils/activite.dart';
import 'package:rempart_app/core/utils/avatar_anime.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/client_rempart.dart';
import 'package:rempart_app/presentation/widgets/chat/message_bubble.dart';
import 'package:rempart_app/presentation/widgets/chat/panneau_agent.dart';
import 'package:rempart_app/presentation/widgets/common/user_avatar.dart';

/// Base factice : le moindre accès lèverait, ce qui prouve qu'il n'y en a pas.
class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _agent = '@heimdall:rempart.test';
const _personne = '@lea:rempart.test';

void main() {
  final client = ClientRempart('test', database: _BaseFactice());

  /// Un tête-à-tête avec [contact], ou un groupe sans lui.
  Room salon({String? contact}) => Room(
    id: RoomId('!salon:rempart.test'),
    client: client,
    summary: RoomSummary.fromJson({
      'm.heroes': contact == null ? [_agent, _personne] : [contact],
    }),
  );

  Future<UserAvatar> avatarDe(
    WidgetTester t,
    String expediteur,
    Room room,
  ) async {
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          // Seul l'agent a un kit d'images.
          kitAvatarProvider.overrideWith(
            (ref, mxid) async =>
                mxid == _agent ? {'neutre': Uri.parse('mxc://x/neutre')} : null,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MessageBubble(
              event: Event(
                type: EventTypes.Message,
                content: {'msgtype': MessageTypes.Text, 'body': 'Bonjour'},
                room: room,
                eventId: EventId(r'$1'),
                senderId: UserId(expediteur),
                originServerTs: DateTime(2026, 12, 16, 12),
              ),
              isMine: false,
              showAvatar: true,
            ),
          ),
        ),
      ),
    );
    await t.pump();
    return t.widget<UserAvatar>(find.byType(UserAvatar));
  }

  // Le libellé que lit un lecteur d'écran, et que porte l'appui.
  Finder enGrand() => find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.label == "Voir l'avatar en grand",
  );

  testWidgets("en tête-à-tête, l'agent a un avatar plus grand, à ouvrir", (
    t,
  ) async {
    final avatar = await avatarDe(t, _agent, salon(contact: _agent));
    expect(avatar.size, tailleAvatarAgent);
    expect(tailleAvatarAgent, greaterThanOrEqualTo(56));
    expect(enGrand(), findsOneWidget);
  });

  testWidgets('une personne garde son petit avatar', (t) async {
    final avatar = await avatarDe(t, _personne, salon(contact: _personne));
    expect(avatar.size, 32);
    expect(enGrand(), findsNothing);
  });

  testWidgets('dans un groupe, même un agent garde le petit avatar', (t) async {
    final avatar = await avatarDe(t, _agent, salon());
    expect(avatar.size, 32);
    expect(enGrand(), findsNothing);
  });

  group('PanneauAgent', () {
    /// Le panneau de l'agent, quand [dernier] vient d'arriver, et ce que
    /// l'agent dit faire ([activite]).
    Future<void> panneau(
      WidgetTester t,
      Event dernier, {
      ActiviteAgent? activite,
    }) async {
      final room = salon(contact: _agent)
        // ignore: invalid_use_of_internal_member
        ..lastEvent = dernier;
      // Un nouveau ProviderScope, pas l'ancien aux surcharges figées.
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            matrixClientProvider.overrideWithValue(null),
            // Sans images : seul ce que dit le panneau est en jeu ici.
            kitAvatarProvider.overrideWith((ref, mxid) async => null),
            kitAvatarOriginalProvider.overrideWith((ref, mxid) async => null),
            activiteAgentsProvider.overrideWith(
              (ref, roomId) => Stream.value({_agent: ?activite}),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: PanneauAgent(
                room: room,
                mxid: _agent,
                nom: 'Heimdall',
                taille: 96,
                pastille: (enfant) => enfant,
                onTapNom: () {},
              ),
            ),
          ),
        ),
      );
      await t.pump();
    }

    Event message(String expediteur, DateTime quand) => Event(
      type: EventTypes.Message,
      content: {'msgtype': MessageTypes.Text, 'body': 'Bonjour'},
      room: salon(contact: _agent),
      eventId: EventId(r'$dernier'),
      senderId: UserId(expediteur),
      originServerTs: quand,
    );

    testWidgets('après mon message, son nom et « Réfléchit… »', (t) async {
      await panneau(t, message('@moi:rempart.test', DateTime.now()));
      expect(find.text('Heimdall'), findsOneWidget);
      expect(find.text('Réfléchit…'), findsOneWidget);
      expect(find.byIcon(Icons.psychology_outlined), findsOneWidget);
    });

    test(
      'taille : à mi-chemin de la pastille (44) et de la 164 (140)',
      () {
        // Le téléphone de John, celui de la capture de REMPART-54.
        expect(PanneauAgent.tailleAvatar(const Size(432, 937)), closeTo(94, 1));
        // Petit écran : le plancher. Tablette : le plafond.
        expect(PanneauAgent.tailleAvatar(const Size(360, 640)), 64);
        expect(PanneauAgent.tailleAvatar(const Size(800, 1400)), 96);
        // Écran étroit : la place laissée entre les boutons du haut.
        expect(PanneauAgent.tailleAvatar(const Size(320, 900)), 80);
      },
    );

    testWidgets("ce que l'agent dit faire remplace « Réfléchit… »", (t) async {
      // Son dernier message date : sans signal, il serait au repos.
      final ancien = message(
        _agent,
        DateTime.now().subtract(const Duration(seconds: 10)),
      );
      await panneau(
        t,
        ancien,
        activite: (
          etat: BoucleAvatar.travaille,
          libelle: '🔎 Cherche sur le web',
          ts: DateTime.now(),
        ),
      );
      expect(find.text('🔎 Cherche sur le web'), findsOneWidget);
      // Son emoji suffit : pas d'icône d'état à côté.
      expect(find.byType(Icon), findsNothing);

      // Sans libellé, son état.
      await panneau(
        t,
        ancien,
        activite: (
          etat: BoucleAvatar.reflechit,
          libelle: '',
          ts: DateTime.now(),
        ),
      );
      expect(find.text('Réfléchit…'), findsOneWidget);
      expect(find.byIcon(Icons.psychology_outlined), findsOneWidget);

      // « parle » ne dit quelque chose que s'il a un libellé.
      await panneau(
        t,
        ancien,
        activite: (etat: BoucleAvatar.parle, libelle: '', ts: DateTime.now()),
      );
      expect(find.byType(Icon), findsNothing);
      await panneau(
        t,
        ancien,
        activite: (
          etat: BoucleAvatar.parle,
          libelle: 'Rédige la réponse',
          ts: DateTime.now(),
        ),
      );
      expect(find.text('Rédige la réponse'), findsOneWidget);
    });

    testWidgets('au repos, son nom seul', (t) async {
      await panneau(
        t,
        message(_agent, DateTime.now().subtract(const Duration(seconds: 10))),
      );
      expect(find.text('Heimdall'), findsOneWidget);
      expect(find.text('Réfléchit…'), findsNothing);
      expect(find.byType(Icon), findsNothing);
    });
  });
}
