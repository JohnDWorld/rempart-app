import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/models/matrix_extensions.dart';

/// Base factice : le client n'y touche pas pour ce qu'on vérifie ici.
class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Ce que dit une pièce jointe vient de l'expéditeur : un autre client peut
/// écrire un nombre à virgule là où l'app attend un entier. La bulle, l'aperçu
/// et le lecteur lisent tous `fileInfo`, qui ne doit pas lever.
void main() {
  final room = Room(
    id: RoomId('!pj:rempart.test'),
    client: Client('test', database: _BaseFactice()),
  );

  Event media(Map<String, Object?> contenu) => Event(
        type: EventTypes.Message,
        content: {'msgtype': MessageTypes.Video, ...contenu},
        room: room,
        eventId: EventId(r'$pj'),
        senderId: UserId('@autre:rempart.test'),
        originServerTs: DateTime(2026, 12, 24),
      );

  test('des champs au mauvais type sont ignorés, pas fatals', () {
    final infos = media({
      'body': 12,
      'filename': true,
      'info': {
        'mimetype': 1,
        'size': 1234567.0,
        'w': '640',
        'h': 480.5,
        'duration': 4321.5,
        'thumbnail_url': 3,
      },
    }).fileInfo;

    expect(infos?.fileName, 'fichier');
    expect(infos?.width, isNull);
    expect(infos?.duration, isNull);
  });

  test('un « info » qui n’est pas un objet ne casse rien', () {
    expect(media({'body': 'a.mp4', 'info': 'x'}).fileInfo, isNull);
  });
}
