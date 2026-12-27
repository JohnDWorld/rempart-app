import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/core/utils/apercu_notification.dart';
import 'package:rempart_app/data/services/push_contenu.dart';

class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// La base du téléphone vue par sqflite : tous les clients ouverts sur le
/// même fichier reçoivent la même, et le premier `dispose` la referme pour
/// tous.
class _Fichier {
  int ouvertures = 0;
  bool fermee = false;
}

class _Salon extends Room {
  _Salon(Client client, RoomId id) : super(id: id, client: client);

  @override
  Future<Event?> getEventById(EventId eventID) async => null;
}

/// Un client éphémère réduit à ce que lit `apercuDuPush`.
class _ClientFactice extends Client {
  _ClientFactice(this.fichier, {this.lu = false, this.connecte = true, this.reaction = false})
      : super('test', database: _BaseFactice());

  final _Fichier fichier;
  final bool lu;
  final bool connecte;

  /// Le push annonce une réaction, dont le message visé reste introuvable
  /// (réseau coupé au réveil).
  final bool reaction;

  @override
  bool isLogged() => connecte;

  @override
  Future<Event?> getEventByPushNotification(
    PushNotification notification, {
    bool storeInDatabase = true,
    Duration timeoutForServerRequests = const Duration(seconds: 8),
    bool returnNullIfSeen = true,
  }) async {
    // Le déchiffrement prend du temps, inégal d'un message à l'autre : les
    // push d'une rafale se chevauchent, et le premier fini n'est pas le
    // dernier lancé.
    final rang = int.tryParse(notification.eventId!.substring(2)) ?? 0;
    await Future<void>.delayed(Duration(milliseconds: 20 + 40 * rang));
    if (fichier.fermee) {
      throw StateError('This database has already been closed');
    }
    if (lu) return null;
    return Event(
      type: reaction ? EventTypes.Reaction : EventTypes.Message,
      content: reaction
          ? {
              'm.relates_to': {
                'rel_type': 'm.annotation',
                'event_id': r'$vise',
                'key': '✅',
              },
            }
          : {
              'msgtype': MessageTypes.Text,
              'body': 'Message ${notification.eventId}',
            },
      room: _Salon(this, notification.roomId!),
      eventId: notification.eventId!,
      senderId: UserId('@u_0123456789abcdef0123456789abcdef:rempart.test'),
      originServerTs: DateTime(2026, 12, 21),
    );
  }

  @override
  Future<CachedProfileInformation> getUserProfile(
    String userId, {
    Duration timeout = const Duration(seconds: 30),
    Duration maxCacheAge = const Duration(days: 1),
  }) async =>
      CachedProfileInformation.fromProfile(
        ProfileInformation(displayname: 'Agent Essai'),
        outdated: false,
        updated: DateTime(2026, 12, 21),
      );

  @override
  Future<void> dispose({bool closeDatabase = true}) async {
    fichier.fermee = true;
  }
}

void main() {
  Future<List<ApercuNotification?>> rafale(_Fichier fichier, int n) =>
      Future.wait([
        for (var i = 0; i < n; i++)
          apercuDuPush(
            roomId: '!agent:rempart.test',
            eventId: '\$m$i',
            ouvrir: () async {
              fichier.ouvertures++;
              return _ClientFactice(fichier);
            },
          ),
      ]);

  test('une rafale de push garde le nom et le texte de chaque message',
      () async {
    final fichier = _Fichier();
    final apercus = await rafale(fichier, 3);

    expect([for (final a in apercus) a?.texte], [
      r'Message $m0',
      r'Message $m1',
      r'Message $m2',
    ]);
    expect([for (final a in apercus) a?.titre], everyElement('Agent Essai'));
    // Un seul client pour la rafale, refermé quand le dernier a fini.
    await pumpEventQueue();
    expect(fichier.ouvertures, 1);
    expect(fichier.fermee, isTrue);
  });

  test('la rafale suivante rouvre un client neuf', () async {
    await rafale(_Fichier(), 2);
    final fichier = _Fichier();
    final apercus = await rafale(fichier, 2);

    expect(apercus.every((a) => a?.texte != null), isTrue);
    expect(fichier.ouvertures, 1);
  });

  test('un message déjà lu ailleurs ne donne rien, pas même l avis neutre',
      () async {
    final apercu = await apercuDuPush(
      roomId: '!agent:rempart.test',
      eventId: r'$lu',
      ouvrir: () async => _ClientFactice(_Fichier(), lu: true),
    );
    expect(identical(apercu, dejaLu), isTrue);
  });

  // Déconnecté hors ligne, le téléphone reste inscrit sur le serveur, qui
  // continue de le réveiller (REMPART-95).
  test('un compte déconnecté ne reçoit pas même l avis neutre', () async {
    final apercu = await apercuDuPush(
      roomId: '!agent:rempart.test',
      eventId: r'$m0',
      ouvrir: () async => _ClientFactice(_Fichier(), connecte: false),
    );
    expect(identical(apercu, dejaLu), isTrue);
  });

  test('une réaction dont le message est introuvable ne sonne pas', () async {
    final apercu = await apercuDuPush(
      roomId: '!a:rempart.test',
      eventId: r'$e1',
      ouvrir: () async => _ClientFactice(_Fichier(), reaction: true),
    );

    // null ferait afficher « Nouveau message », sans contenu.
    expect(apercu, same(dejaLu));
  });
}
