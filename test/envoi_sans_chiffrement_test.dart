// Une pièce jointe relancée (« Réessayer », ou reprise au démarrage) dans un
// salon chiffré quand le chiffrement ne tourne pas : le fichier partait EN
// CLAIR sur le serveur, le message seul étant refusé ensuite (REMPART-126).

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/client_rempart.dart';
import 'package:rempart_app/data/services/matrix_service.dart';

import 'banc_stockage.dart';

const salonId = RoomId('!chiffre:rempart.test');

class _Client extends ClientRempart {
  _Client(DatabaseApi base, http.Client reseau)
      : super('essai', database: base, reseau: reseau);

  @override
  UserId get userID => UserId('@moi:rempart.test');
}

void main() {
  // Ce que le serveur reçoit : rien ne doit y arriver.
  final recu = <String>[];
  late HttpServer serveur;
  late _Client client;
  late Room salon;

  setUp(() async {
    recu.clear();
    // Le document en flux passe par son propre client HTTP.
    serveur = (await HttpServer.bind(InternetAddress.loopbackIPv4, 0))
      ..listen((requete) async {
      await requete.drain<void>();
      recu.add(requete.uri.path);
      final reponse = requete.response
        ..write('{"content_uri":"mxc://rempart.test/a"}');
      await reponse.close();
      });
    addTearDown(() => serveur.close(force: true));
    client = _Client(
      await ouvrirBase(Stockage()),
      MockClient((requete) async {
        final chemin = requete.url.path;
        if (chemin.contains('upload')) recu.add(chemin);
        return http.Response(
          '{"content_uri":"mxc://rempart.test/a","versions":["v1.11"],'
          r'"m.upload.size":1000000,"event_id":"$e"}',
          200,
        );
      }),
    )
      ..homeserver = Uri.parse('http://127.0.0.1:${serveur.port}')
      ..accessToken = 'jeton';
    salon = Room(id: salonId, client: client);
    // ignore: invalid_use_of_internal_member
    salon.setState(
      Event(
        type: EventTypes.Encryption,
        content: {'algorithm': Client.supportedGroupEncryptionAlgorithms.first},
        stateKey: '',
        room: salon,
        eventId: EventId(r'$chiffrement'),
        senderId: client.userID,
        originServerTs: DateTime(2026),
      ),
    );
    client.rooms.add(salon);
    expect(client.encryptionEnabled, isFalse);
  });

  Event enEchec(
    String type, {
    Map<String, dynamic> unsigned = const {},
  }) =>
      Event(
        type: EventTypes.Message,
        content: {'msgtype': type, 'body': 'fichier', 'filename': 'fichier'},
        eventId: EventId('txn1'),
        senderId: client.userID,
        originServerTs: DateTime(2026),
        room: salon,
        status: EventStatus.error,
        unsigned: {...unsigned, 'transaction_id': 'txn1'},
      );

  /// L'état que la bulle finit par montrer.
  Future<EventStatus> relancer(Event message) async {
    final etats = <EventStatus>[];
    final ecoute = client.onTimelineEvent.stream.listen(
      (e) => etats.add(e.status),
    );
    MatrixService.instance.renvoyer(message);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await ecoute.cancel();
    return etats.last;
  }

  test('une photo relancée ne part pas et reste en échec', () async {
    await client.database.storeFile(
      Uri.parse('cache://file/txn1'),
      Uint8List.fromList([1, 2, 3]),
      DateTime.now().millisecondsSinceEpoch,
    );
    final etat = await relancer(enEchec(MessageTypes.Image));
    expect(recu, isEmpty);
    expect(etat, EventStatus.error);
  });

  test('un document relancé ne part pas et reste en échec', () async {
    final dossier = await Directory.systemTemp.createTemp('envoi');
    addTearDown(() => dossier.delete(recursive: true));
    final copie = await File('${dossier.path}/doc').writeAsBytes([1, 2, 3]);
    final etat = await relancer(
      enEchec(
        MessageTypes.File,
        unsigned: {'fr.rempart.fichier': copie.path},
      ),
    );
    expect(recu, isEmpty);
    expect(etat, EventStatus.error);
  });
}
