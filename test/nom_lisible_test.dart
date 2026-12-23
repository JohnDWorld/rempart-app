// Monter l'état d'un salon sans serveur passe par des membres internes du SDK.
// ignore_for_file: invalid_use_of_internal_member
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/models/matrix_extensions.dart';

class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _humain = '@u_cac4cfdb367a40668f816e51487fb3bf:rempart.test';

/// Un tête-à-tête tel qu'il arrive au démarrage : le contact n'est connu que
/// par son identifiant, et son état de membre seulement si on le donne.
Room _teteATete(String contact, {String? nomDuMembre}) {
  final room = Room(
    id: RoomId('!r:rempart.test'),
    client: Client('test', database: _BaseFactice()),
    summary: RoomSummary.fromJson({
      'm.heroes': [contact],
    }),
  );
  if (nomDuMembre != null) {
    room.setState(
      StrippedStateEvent(
        type: EventTypes.RoomMember,
        stateKey: contact,
        senderId: UserId(contact),
        content: {'membership': 'join', 'displayname': nomDuMembre},
      ),
    );
  }
  return room;
}

void main() {
  group('Room.displayName', () {
    test("ne rend jamais l'identifiant d'une personne", () {
      expect(_teteATete(_humain).displayName, nomInconnu);
      expect(_teteATete(_humain).nomLisible, isNull);
    });

    test("ni le localpart que Synapse pose d'office comme nom", () {
      final room = _teteATete(
        _humain,
        nomDuMembre: 'u_cac4cfdb367a40668f816e51487fb3bf',
      );
      expect(room.displayName, nomInconnu);
    });

    test('rend le nom du membre, et celui d’un bot', () {
      expect(_teteATete(_humain, nomDuMembre: 'Léa').displayName, 'Léa');
      expect(
        _teteATete('@hermes_bot:rempart.test').displayName,
        'hermes_bot',
      );
    });
  });

  test("l'aperçu d'une arrivée ne montre pas d'identifiant", () {
    final room = _teteATete(_humain);
    room.lastEvent = Event(
      room: room,
      type: EventTypes.RoomMember,
      stateKey: _humain,
      senderId: UserId(_humain),
      eventId: EventId(r'$a'),
      originServerTs: DateTime(2026),
      content: {'membership': 'join'},
    );
    expect(room.lastMessageText, 'Quelqu’un a rejoint');
  });

  group('estUnIdentifiant', () {
    test('reconnaît un mxid complet et son localpart', () {
      const mxid = '@u_cac4cfdb367a40668f816e51487fb3bf:100.64.0.10';
      expect(estUnIdentifiant(mxid, mxid), isTrue);
      expect(
        estUnIdentifiant('u_cac4cfdb367a40668f816e51487fb3bf', mxid),
        isTrue,
      );
    });

    test('laisse passer un vrai nom', () {
      const mxid = '@u_cac4cfdb367a40668f816e51487fb3bf:100.64.0.10';
      expect(estUnIdentifiant('Bérénice', mxid), isFalse);
    });

    test('reconnaît le localpart « embelli » par le SDK', () {
      // Ce qu'a affiché une notification le 2026-09-28, au premier message
      // d'un nouveau contact : `calcDisplayname` sans nom connu.
      const mxid = '@u_ae9db05926aa43da8aef8cc869f13a54:rempart-messenger.fr';
      expect(
        estUnIdentifiant('U Ae9db05926aa43da8aef8cc869f13a54', mxid),
        isTrue,
      );
    });

    test("n'écarte pas un bot dont le nom embelli est le vrai nom", () {
      // « Hermes Bot » n'est pas un identifiant engendré : c'est son nom.
      const mxid = '@hermes_bot:100.64.0.10';
      expect(estUnIdentifiant('Hermes Bot', mxid), isFalse);
    });

    test("laisse passer le nom d'un bot, qui EST son localpart", () {
      // Un bot s'appelle vraiment « hermes_bot » : le nom coïncide avec le
      // localpart sans être pour autant un identifiant illisible.
      const mxid = '@hermes_bot:100.64.0.10';
      expect(estUnIdentifiant('hermes_bot', mxid), isFalse);
    });
  });
}
