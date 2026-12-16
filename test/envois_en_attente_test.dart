import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:rempart_app/core/utils/envois_en_attente.dart';
import 'package:rempart_app/data/services/client_rempart.dart';

/// Base factice : le client n'y touche pas pour ce qu'on vérifie ici.
class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _moi = '@moi:rempart.test';

void main() {
  group('panne de réseau ou refus', () {
    test('une coupure s’attend', () {
      expect(estUnePanneReseau(const SocketException('hors ligne')), isTrue);
      expect(estUnePanneReseau(http.ClientException('hors ligne')), isTrue);
      expect(estUnePanneReseau(TimeoutException('silence')), isTrue);
    });

    test('un refus du serveur ou du disque est définitif', () {
      expect(
        estUnePanneReseau(
          MatrixException.fromJson({'errcode': 'M_FORBIDDEN', 'error': 'non'}),
        ),
        isFalse,
      );
      expect(estUnePanneReseau(FileTooBigMatrixException(300, 200)), isFalse);
      expect(estUnePanneReseau(EventTooLarge(60000, 70000)), isFalse);
      // Une IOException, mais pas une coupure : attendre une semaine ne la
      // ferait pas partir.
      expect(estUnePanneReseau(const FileSystemException('disparu')), isFalse);
    });
  });

  group('messages à reprendre au démarrage', () {
    late Room salon;

    Event message(
      String txid, {
      required int minute,
      String expediteur = _moi,
      EventStatus statut = EventStatus.sending,
    }) =>
        Event(
          type: EventTypes.Message,
          content: {'msgtype': MessageTypes.Text, 'body': txid},
          room: salon,
          eventId: EventId(txid),
          senderId: UserId(expediteur),
          originServerTs: DateTime(2026, 12, 16, 12, minute),
          status: statut,
          unsigned: {'transaction_id': txid},
        );

    setUp(() {
      salon = Room(
        id: RoomId('!salon:rempart.test'),
        client: ClientRempart('test', database: _BaseFactice()),
      );
    });

    test('les miens en attente, du plus ancien au plus récent', () {
      final reprendre = aReprendre(
        [
          message('trois', minute: 3),
          message('un', minute: 1),
          message('deux', minute: 2),
        ],
        moi: _moi,
        enCours: const [],
      );
      expect(reprendre.map((e) => e.transactionId), ['un', 'deux', 'trois']);
    });

    test('dans l’ordre de l’écriture, pas de l’heure réécrite', () {
      // Le SDK repose un message à l'heure de chaque tentative : « un »,
      // écrit le premier, porte une heure plus récente que « deux ».
      final un = message('Rempart Messenger-1-1000', minute: 9);
      final deux = message('Rempart Messenger-2-1001', minute: 2);
      final reprendre = aReprendre([deux, un], moi: _moi, enCours: const []);
      expect(reprendre, [un, deux]);
    });

    test('ni ceux des autres, ni ceux en échec, ni ceux déjà en route', () {
      final reprendre = aReprendre(
        [
          message('autre', minute: 1, expediteur: '@lea:rempart.test'),
          message('refuse', minute: 2, statut: EventStatus.error),
          message('en_route', minute: 3),
          message('oublie', minute: 4),
        ],
        moi: _moi,
        enCours: const ['en_route'],
      );
      expect(reprendre.map((e) => e.transactionId), ['oublie']);
    });

    test('la copie en échec garde le contenu et la transaction', () {
      final copie = enEchec(message('un', minute: 1));
      expect(copie.status, EventStatus.error);
      expect(copie.transactionId, 'un');
      expect(copie.content['body'], 'un');
    });
  });
}
