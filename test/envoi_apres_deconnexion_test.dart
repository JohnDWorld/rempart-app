import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/client_rempart.dart';

class _Base implements DatabaseApi {
  @override
  Future<void> clear() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Le SDK retente un envoi pendant une semaine, et le client Matrix sert aussi
/// au compte suivant : un message laissé en attente partait avec son jeton, ou
/// faisait apparaître chez lui le salon et le texte du précédent.
void main() {
  test('un message écrit avant la déconnexion ne part plus après', () async {
    final envois = <String>[];
    final client = ClientRempart(
      'test',
      database: _Base(),
      reseau: MockClient((requete) async {
        envois.add(requete.url.pathSegments.last);
        return http.Response(r'{"event_id":"$e"}', 200);
      }),
    );
    Future<EventId> envoyer(String txid) => client.sendMessage(
          RoomId('!a:rempart.test'),
          EventTypes.Message,
          txid,
          {'msgtype': MessageTypes.Text, 'body': 'secret'},
        );

    final enAttente = client.generateUniqueTransactionId();
    await client.clear(reason: SessionClearReason.logout);
    // Le compte suivant se connecte sur le même client.
    client
      ..homeserver = Uri.parse('http://rempart.test')
      ..accessToken = 'jeton-du-suivant';

    await expectLater(envoyer(enAttente), throwsA(isA<EnvoiAnnule>()));
    expect(envois, isEmpty);

    await Future<void>.delayed(const Duration(milliseconds: 5));
    final neuf = client.generateUniqueTransactionId();
    await envoyer(neuf);
    expect(envois, [neuf]);
  });
}
