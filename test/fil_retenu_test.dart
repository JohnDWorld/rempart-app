import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/core/utils/fil_retenu.dart';

/// Base factice : le client n'y touche pas pour ce qu'on vérifie ici.
class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Un message : sa clé, préfixée de « ici » quand il est parti de cet appareil.
// Le fil va du plus récent au plus ancien.
List<String> _retenu(List<String> fil, Set<String>? connus) => filRetenu(
      fil,
      connus,
      cle: (m) => m,
      dIci: (m) => m.startsWith('ici'),
    );

void main() {
  test('en bas du fil, tout passe', () {
    expect(_retenu(['c', 'b', 'a'], null), ['c', 'b', 'a']);
  });

  test('en relisant, les nouveaux venus d ailleurs attendent', () {
    expect(_retenu(['d', 'c', 'b', 'a'], {'b', 'a'}), ['b', 'a']);
  });

  test("l'historique chargé en haut passe", () {
    expect(_retenu(['c', 'b', 'a'], {'b'}), ['b', 'a']);
  });

  test('ce que j envoie d ici passe', () {
    expect(_retenu(['d', 'ici-c', 'b'], {'b'}), ['ici-c', 'b']);
  });

  test('un fil entièrement remplacé ne laisse pas un écran vide', () {
    expect(_retenu(['y', 'x'], {'a'}), ['y', 'x']);
  });

  test("mon message venu d'un autre appareil n'est pas parti d'ici", () {
    final room = Room(
      id: RoomId('!fil:rempart.test'),
      client: Client('test', database: _BaseFactice()),
    );
    Event message(Map<String, Object?>? unsigned) => Event(
          type: EventTypes.Message,
          content: {'msgtype': MessageTypes.Text, 'body': 'x'},
          room: room,
          eventId: EventId(r'$m'),
          senderId: UserId('@moi:rempart.test'),
          originServerTs: DateTime(2026, 12, 23),
          unsigned: unsigned,
        );

    expect(partiDIci(message({'transaction_id': 'txn-1'})), isTrue);
    expect(partiDIci(message(null)), isFalse);
  });
}
