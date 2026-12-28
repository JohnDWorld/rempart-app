// Une clé qui arrive : `Timeline` déchiffre et réécrit `events[i]`, `i` figé
// avant l'attente (matrix 21.0.0). Ce qui bouge la liste pendant ce temps lui
// fait écraser un voisin.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart';
import 'package:matrix/src/models/timeline_chunk.dart';
import 'package:rempart_app/data/services/client_rempart.dart';
import 'package:rempart_app/data/services/fil_stable.dart';

const salon = RoomId('!fil:rempart.test');

class _Base implements DatabaseApi {
  Future<void>? _avant;

  /// Une transaction à la fois, comme la vraie base.
  @override
  Future<void> transaction(Future<void> Function() action) {
    final avant = _avant ?? Future<void>.value();
    return _avant = avant.then((_) => action());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Chiffrement implements Encryption {
  final demande = Completer<void>();
  final rendre = Completer<void>();

  @override
  bool get enabled => true;

  @override
  Future<Event> decryptRoomEvent(
    Event event, {
    bool store = false,
    EventUpdateType updateType = EventUpdateType.timeline,
    bool waitForKeyBackupAndRetry = false,
  }) async {
    demande.complete();
    await rendre.future;
    return _message(event.room, '${event.eventId}', 'clair');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client extends ClientRempart {
  _Client() : super('essai', database: _Base());

  final chiffrement = _Chiffrement();

  @override
  Encryption get encryption => chiffrement;

  @override
  bool get encryptionEnabled => true;
}

Event _message(
  Room room,
  String id,
  String body, {
  EventStatus status = EventStatus.synced,
}) =>
    Event(
      type: EventTypes.Message,
      content: {'msgtype': 'm.text', 'body': body},
      eventId: EventId(id),
      senderId: UserId('@bob:rempart.test'),
      originServerTs: DateTime(2026),
      room: room,
      status: status,
    );

void main() {
  late _Client client;
  late Timeline fil;

  /// Un fil : un envoi en échec, puis deux, un illisible, un.
  Future<void> ouvrir() async {
    client = _Client();
    final room = Room(id: salon, client: client);
    client.rooms.add(room);
    fil = Timeline(
      room: room,
      chunk: TimelineChunk(
        events: [
          _message(room, 'txn', 'echec', status: EventStatus.error),
          _message(room, r'$3', 'trois'),
          Event(
            type: EventTypes.Encrypted,
            content: {'msgtype': MessageTypes.BadEncrypted, 'session_id': 's'},
            eventId: EventId(r'$2'),
            senderId: UserId('@bob:rempart.test'),
            originServerTs: DateTime(2026),
            room: room,
          ),
          _message(room, r'$1', 'un'),
        ],
      ),
    );
    addTearDown(fil.cancelSubscriptions);
    stabiliserFil(fil);
  }

  List<String> contenu() => [for (final e in fil.events) e.body];

  /// La clé arrive ; [pendant] se joue avant la fin du déchiffrement.
  Future<void> cleRecue(Future<void> Function() pendant) async {
    await ouvrir();
    client.getRoomById(salon)!.onSessionKeyReceived.add('s');
    await client.chiffrement.demande.future;
    await pendant();
    client.chiffrement.rendre.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  test('un message synchronisé pendant le déchiffrement attend son tour',
      () async {
    late Future<void> ecriture;
    await cleRecue(() async {
      ecriture = client.database.transaction(() async {
        fil.events.insert(0, _message(fil.room, r'$4', 'quatre'));
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await ecriture;
    expect(contenu(), ['quatre', 'echec', 'trois', 'clair', 'un']);
  });

  test('un envoi annulé pendant le déchiffrement ne décale rien', () async {
    await cleRecue(() async {
      client.onCancelSendEvent.add(EventId('txn'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    expect(contenu(), ['trois', 'clair', 'un']);
  });

  test('un fil vidé par une synchronisation trouée reste juste', () async {
    await cleRecue(() async {
      // Ce que fait `_removeEventsNotInThisSync`.
      fil.events
        ..clear()
        ..add(_message(fil.room, r'$9', 'neuf'));
    });
    expect(contenu(), ['neuf']);
  });
}
