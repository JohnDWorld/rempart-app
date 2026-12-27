import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/client_rempart.dart';

class _Base implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Le SDK ne borne que la lecture d'une réponse : sur une connexion figée, le
/// téléversement d'une photo n'aboutissait jamais, l'album restait sur
/// « Préparation » et la file du salon attendait derrière (REMPART-95).
void main() {
  testWidgets('un téléversement sans réponse finit par échouer',
      (tester) async {
    final client = ClientRempart(
      'test',
      database: _Base(),
      reseau: MockClient.streaming(
        (_, _) => Completer<http.StreamedResponse>().future,
      ),
    );
    Object? erreur;
    unawaited(
      client.httpClient
          .post(
            Uri.parse('https://hs.test/_matrix/media/v3/upload'),
            body: Uint8List(40000),
          )
          .then((_) {}, onError: (Object e) => erreur = e),
    );

    // Une minute, plus deux secondes pour 40 000 octets à 20 Ko/s.
    await tester.pump(const Duration(seconds: 61));
    expect(erreur, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(erreur, isA<TimeoutException>());
  });
}
