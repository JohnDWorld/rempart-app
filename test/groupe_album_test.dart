import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/core/utils/groupe_album.dart';
import 'package:rempart_app/data/models/matrix_extensions.dart';

/// Base factice : le client n'y touche pas pour ce qu'on vérifie ici.
class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Le regroupement des médias d'un même envoi.
///
/// La règle décide de ce qu'on voit côte à côte : trop large, elle
/// rassemblerait des photos qui n'ont pas été envoyées ensemble et fausserait
/// l'ordre du fil ; trop étroite, elle ne grouperait rien.
void main() {
  final room = Room(
    id: RoomId('!album:rempart.test'),
    client: Client('test', database: _BaseFactice()),
  );

  var numero = 0;
  Event media(
    String? album,
    String expediteur, {
    String type = MessageTypes.Image,
  }) =>
      Event(
        type: EventTypes.Message,
        content: {
          'msgtype': type,
          'body': 'media',
          if (album != null) 'fr.rempart.album': {'id': album},
        },
        room: room,
        eventId: EventId('\$m${numero++}'),
        senderId: UserId('@$expediteur:rempart.test'),
        originServerTs: DateTime(2026, 12, 10),
      );

  /// Chaque groupe, réduit à l'identifiant d'album de ses membres.
  List<List<String>> grouper(List<Event> evenements) => [
        for (final g in grouperParAlbum(evenements))
          [for (final e in g) e.albumId ?? 'seul'],
      ];

  test('des messages ordinaires restent séparés', () {
    expect(
      grouper([media(null, 'john'), media(null, 'john'), media(null, 'be')]),
      [['seul'], ['seul'], ['seul']],
    );
  });

  test('trois photos du même envoi tiennent en un groupe', () {
    expect(
      grouper([media('a1', 'john'), media('a1', 'john'), media('a1', 'john')]),
      [['a1', 'a1', 'a1']],
    );
  });

  test('photos et vidéos du même envoi tiennent en un groupe', () {
    expect(
      grouper([
        media('a1', 'john'),
        media('a1', 'john', type: MessageTypes.Video),
      ]),
      [['a1', 'a1']],
    );
  });

  test('un message glissé au milieu coupe le groupe', () {
    // Sinon la grille rassemblerait des photos qu'on n'a pas vues côte à
    // côte, et l'ordre du fil deviendrait faux.
    expect(
      grouper([media('a1', 'john'), media(null, 'john'), media('a1', 'john')]),
      [['a1'], ['seul'], ['a1']],
    );
  });

  test('deux expéditeurs ne partagent pas un album', () {
    expect(
      grouper([media('a1', 'john'), media('a1', 'be')]),
      [['a1'], ['a1']],
    );
  });

  test('deux envois distincts restent distincts', () {
    expect(
      grouper([media('a1', 'john'), media('a2', 'john')]),
      [['a1'], ['a2']],
    );
  });

  test("un fichier de l'envoi reste à part, comme un fichier", () {
    // La mosaïque ne dessine que des photos et des vidéos : un .txt y
    // devenait une image cassée.
    final groupes = grouperParAlbum([
      media('a1', 'john'),
      media('a1', 'john'),
      media('a1', 'john', type: MessageTypes.File),
      media('a1', 'john', type: MessageTypes.Audio),
    ]);
    expect([for (final g in groupes) g.length], [2, 1, 1]);
    expect(groupes[1].single.messageType, MessageTypes.File);
    expect(groupes[2].single.messageType, MessageTypes.Audio);
  });

  test("une photo qui suit un fichier de l'envoi ne s'y rattache pas", () {
    final groupes = grouperParAlbum([
      media('a1', 'john', type: MessageTypes.File),
      media('a1', 'john'),
      media('a1', 'john'),
    ]);
    expect([for (final g in groupes) g.length], [1, 2]);
  });
}
