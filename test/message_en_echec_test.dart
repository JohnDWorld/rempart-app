import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/client_rempart.dart';
import 'package:rempart_app/presentation/widgets/chat/message_bubble.dart';

/// Base factice : le moindre accès lèverait, ce qui prouve qu'il n'y en a pas.
class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _moi = '@moi:rempart.test';

void main() {
  final client = ClientRempart('test', database: _BaseFactice());
  final room = Room(id: RoomId('!salon:rempart.test'), client: client);

  Event message(EventStatus statut) => Event(
        type: EventTypes.Message,
        content: {'msgtype': MessageTypes.Text, 'body': 'Écrit dans le métro'},
        room: room,
        eventId: EventId('txid1'),
        senderId: UserId(_moi),
        originServerTs: DateTime(2026, 12, 16, 12),
        status: statut,
        unsigned: {'transaction_id': 'txid1'},
      );

  group('sous la bulle d’un message pas encore parti', () {
    Future<void> afficher(
      WidgetTester t,
      EventStatus statut, {
      bool horsLigne = false,
      VoidCallback? onReessayer,
      VoidCallback? onSupprimer,
    }) =>
        t.pumpWidget(
          ProviderScope(
            overrides: [
              horsLigneProvider.overrideWith((ref) => Stream.value(horsLigne)),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: MessageBubble(
                  event: message(statut),
                  isMine: true,
                  onReessayer: onReessayer,
                  onSupprimerEnvoi: onSupprimer,
                ),
              ),
            ),
          ),
        );

    testWidgets('en échec : Réessayer et Supprimer', (t) async {
      var relance = 0;
      var retire = 0;
      await afficher(
        t,
        EventStatus.error,
        onReessayer: () => relance++,
        onSupprimer: () => retire++,
      );
      expect(find.text('Non envoyé'), findsOneWidget);
      // Le texte reste à l'écran : rien à recopier.
      expect(find.text('Écrit dans le métro'), findsOneWidget);
      await t.tap(find.text('Réessayer'));
      await t.tap(find.text('Supprimer'));
      expect((relance, retire), (1, 1));
    });

    testWidgets('en attente hors ligne : il partira tout seul', (t) async {
      await afficher(t, EventStatus.sending, horsLigne: true);
      await t.pump();
      expect(find.text('En attente du réseau'), findsOneWidget);
      expect(find.text('Réessayer'), findsNothing);
    });

    testWidgets('en attente en ligne : l’horloge suffit', (t) async {
      await afficher(t, EventStatus.sending);
      await t.pump();
      expect(find.text('En attente du réseau'), findsNothing);
      expect(find.text('Non envoyé'), findsNothing);
    });
  });

  group('un message supprimé avant son envoi', () {
    setUp(() => client.annules
      ..clear()
      ..add('txid1'));

    test('le serveur ne le reçoit pas', () {
      expect(
        () => client.sendMessage(
          room.id,
          EventTypes.Message,
          'txid1',
          {'msgtype': MessageTypes.Text, 'body': 'Écrit dans le métro'},
        ),
        throwsA(isA<EnvoiAnnule>()),
      );
    });

    test('le SDK ne le remet pas dans le fil', () async {
      // La base factice lèverait au premier accès : rien n'est écrit.
      await client.handleSync(
        SyncUpdate(
          nextBatch: '',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(events: [message(EventStatus.error)]),
              ),
            },
          ),
        ),
      );
    });
  });
}
