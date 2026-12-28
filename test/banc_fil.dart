import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/client_rempart.dart';
import 'package:rempart_app/data/services/reparation_fil.dart';

/// Le fil gardé en base (REMPART-115), mêmes cas sur SQLite et IndexedDB.
///
/// [neuf] rend de quoi ouvrir une base vide, et la rouvrir : la rouvrir vaut
/// un redémarrage, plus rien n'est en mémoire.
void essaisDuFil(Future<DatabaseApi> Function() Function() neuf) {
  test('sans lecture concurrente, le trou vide le fil gardé', () async {
    final banc = await _Banc.redemarre(neuf());
    await banc.synchroniser(10, 12, trou: true);
    expect(await banc.fil(), ['12', '11', '10']);
  });

  test('une lecture du fil en cours ne ranime pas l’ancienne liste', () async {
    final banc = await _Banc.redemarre(neuf());
    final enCours = banc.base.getEventList(banc.salon);
    await banc.synchroniser(10, 12, trou: true);
    await enCours;
    expect(await banc.fil(), ['12', '11', '10']);
  });

  test('une lecture n’attend pas la fin d’une boucle de lectures', () async {
    final banc = await _Banc.redemarre(neuf());
    var faites = 0;
    // Au démarrage, l'application relit un à un le fil de chaque salon.
    Future<void> boucle() async {
      for (var i = 0; i < 20; i++) {
        await banc.base.getEventList(banc.salon, onlySending: true);
        faites++;
      }
    }

    final enCours = boucle();
    await banc.base.getEventList(banc.salon);
    expect(faites, lessThan(3));
    await enCours;
  });

  test('une lecture pendant une écriture rend le fil entier', () async {
    final banc = await _Banc.redemarre(neuf());
    late Future<List<Event>> lecture;
    await banc.base.transaction(() async {
      await banc.client.handleSync(synchro(4, 6));
      // Hors de la transaction, comme l'écran d'une conversation.
      lecture = Zone.root.run(() => banc.base.getEventList(banc.salon));
      // Une vraie synchronisation dure : la lecture interroge la base avant
      // que l'écriture soit validée.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(
      [for (final e in await lecture) e.body],
      ['6', '5', '4', '3', '2', '1'],
    );
  });

  test('une page d’historique dépassée par un trou est redemandée', () async {
    final banc = await _Banc.redemarre(neuf(), trou: true);
    final demandes = <String?>[];
    banc.serveur = (depuis) async {
      demandes.add(depuis);
      if (depuis == 'p1') {
        // La synchronisation trouée arrive pendant que la page est en route.
        await banc.synchroniser(10, 12, trou: true);
        return (messages: [0], fin: 'p0', illisibles: false);
      }
      return (messages: [9], fin: 'p9', illisibles: false);
    };
    await banc.client.getRoomById(salonDuFil)!.requestHistory();
    expect(demandes, ['p1', 'p10']);
    expect(await banc.fil(), ['12', '11', '10', '9']);
    expect(banc.client.getRoomById(salonDuFil)!.prev_batch, 'p9');
  });

  test('un ancien message déchiffré après un trou ne revient pas', () async {
    final banc = await _Banc.redemarre(neuf());
    await banc.synchroniser(10, 12, trou: true);
    await banc.base.storeEventUpdate(
      salonDuFil,
      message(1),
      EventUpdateType.history,
      banc.client,
    );
    expect(await banc.fil(), ['12', '11', '10']);
  });

  // `Timeline` demande la suite à partir de `events.length`, qui compte les
  // envois en attente, absents de la liste gardée (matrix 21.0.0).
  for (final enAttente in [1, 3]) {
    test('remonter avec $enAttente envoi(s) en échec ne saute rien', () async {
      final banc = await _Banc.redemarre(neuf());
      await banc.synchroniser(4, 60);
      for (var i = 0; i < enAttente; i++) {
        await banc.base.storeEventUpdate(
          salonDuFil,
          Event(
            type: EventTypes.Message,
            content: {'msgtype': 'm.text', 'body': 'echec$i'},
            eventId: EventId('txn$i'),
            senderId: UserId('@moi:rempart.test'),
            originServerTs: DateTime(2027),
            status: EventStatus.error,
            room: banc.salon,
          ),
          EventUpdateType.timeline,
          banc.client,
        );
      }
      banc.serveur =
          (_) async => (messages: <int>[], fin: null, illisibles: false);
      final fil = await banc.salon.getTimeline(limit: 20);
      addTearDown(fil.cancelSubscriptions);
      var avant = 0;
      while (fil.events.length > avant) {
        avant = fil.events.length;
        await fil.requestHistory(historyCount: 20);
      }
      expect([
        for (final e in fil.events) e.body,
      ], [
        for (var i = 0; i < enAttente; i++) 'echec${enAttente - 1 - i}',
        for (var i = 60; i >= 1; i--) '$i',
      ]);
    });
  }
}

/// La réparation d'une base déjà trouée.
void essaisDeReparation(Future<DatabaseApi> Function() Function() neuf) {
  /// Une base de 187 : 4 à 9 n'ont jamais été gardés.
  Future<(_Banc, ReparationFil)> troue() async {
    final banc = await _Banc.redemarre(neuf());
    await banc.synchroniser(10, 12);
    final reparation = ReparationFil(banc.client);
    await reparation.preparer();
    return (banc, reparation);
  }

  /// Le serveur, en deux pages : tout y est.
  Future<Page> page(String? depuis) async => depuis == null
      ? (messages: [12, 11, 10, 9, 8, 7, 6], fin: 'p6', illisibles: false)
      : (messages: [5, 4, 3, 2, 1], fin: 'p1', illisibles: false);

  const repare = [
    '12', '11', '10', '9', '8', '7', '6', '5', '4', '3', '2', '1', //
  ];

  test('un trou plus profond qu’une page est comblé', () async {
    final (banc, reparation) = await troue();
    expect(await banc.fil(), ['12', '11', '10', '3', '2', '1']);
    expect(reparation.restants.value, {salonDuFil});
    banc.serveur = page;
    await reparation.reparer();
    expect(await banc.fil(), repare);
    expect(banc.salon.prev_batch, 'p1');
    expect(reparation.restants.value, isEmpty);
    expect(reparation.completes, {salonDuFil});

    // Une seule fois : au lancement suivant, plus rien n'est demandé.
    banc.serveur = (_) async => throw StateError('redemandé');
    final encore = ReparationFil(banc.client);
    await encore.preparer();
    await encore.reparer();
    expect(encore.restants.value, isEmpty);
  });

  test('ce que le serveur n’a plus reste dans le fil', () async {
    final (banc, reparation) = await troue();
    // Purgés par la durée de garde : 1 à 5.
    banc.serveur = (_) async =>
        (messages: [12, 11, 10, 9, 8, 7, 6], fin: null, illisibles: false);
    await reparation.reparer();
    expect(
      await banc.fil(),
      ['12', '11', '10', '9', '8', '7', '6', '3', '2', '1'],
    );
    expect(banc.salon.prev_batch, isNull);
    expect(reparation.restants.value, isEmpty);
  });

  test('un message déjà lu garde son texte', () async {
    final (banc, reparation) = await troue();
    // Le serveur ne rend que du chiffré, sans clé sur cet appareil.
    banc.serveur = (depuis) async {
      final p = await page(depuis);
      return (messages: p.messages, fin: p.fin, illisibles: true);
    };
    await reparation.reparer();
    final fil = await banc.fil();
    expect(fil.length, 12);
    expect(fil.sublist(9), ['3', '2', '1']);
  });

  test('un fil intact n’est pas réécrit', () async {
    final (banc, reparation) = await troue();
    banc.serveur = (_) async =>
        (messages: [12, 11, 10, 3, 2, 1, 0], fin: 'p0', illisibles: false);
    await reparation.reparer();
    expect(await banc.fil(), ['12', '11', '10', '3', '2', '1']);
    expect(banc.salon.prev_batch, 'p1');
    expect(reparation.restants.value, isEmpty);
    expect(reparation.completes, isEmpty);
  });

  /// Réparation arrêtée après son premier lot de quatre.
  Future<_Banc> coupee() async {
    final (banc, reparation) = await troue();
    banc.serveur = page;
    reparation
      ..lot = 4
      ..entreDeuxLots = () async => throw StateError('coupée');
    await reparation.reparer();
    expect(await banc.fil(), ['12', '11', '10', '9']);
    return banc;
  }

  test('coupée pendant la réécriture, la liste d’avant revient sans réseau',
      () async {
    final banc = await coupee();
    banc.serveur = (_) async => throw StateError('hors ligne');
    final encore = ReparationFil(banc.client);
    await encore.preparer();
    // La liste d'avant, plus ce que le premier lot avait déjà rapporté.
    expect(await banc.fil(), ['12', '11', '10', '9', '3', '2', '1']);
    expect(encore.restants.value, {salonDuFil});
    banc.serveur = page;
    await encore.reparer();
    expect(await banc.fil(), repare);
    expect(banc.salon.prev_batch, 'p1');
  });

  test('coupée puis trouée par une synchronisation, rien n’est remis', () async {
    final banc = await coupee();
    await banc.synchroniser(30, 31, trou: true);
    await ReparationFil(banc.client).preparer();
    expect(await banc.fil(), ['31', '30']);
  });

  /// La réparation, et [pendant] joué une fois après son premier lot.
  Future<(_Banc, ReparationFil)> entreLots(
    Future<void> Function(_Banc) pendant,
  ) async {
    final (banc, reparation) = await troue();
    banc.serveur = page;
    var joue = false;
    reparation
      ..lot = 4
      ..entreDeuxLots = () async {
        if (joue) return;
        joue = true;
        await pendant(banc);
      };
    await reparation.reparer();
    return (banc, reparation);
  }

  test('une lecture entre deux lots n’attend pas et rend les plus récents',
      () async {
    List<String>? lu;
    final (banc, _) = await entreLots((b) async => lu = await b.fil());
    expect(lu, ['12', '11', '10', '9']);
    expect(await banc.fil(), repare);
  });

  test('un message reçu entre deux lots reste en tête', () async {
    final (banc, _) = await entreLots((b) => b.synchroniser(13, 13));
    expect(await banc.fil(), ['13', ...repare]);
  });

  test('une synchronisation trouée entre deux lots arrête la réécriture',
      () async {
    final (banc, reparation) =
        await entreLots((b) => b.synchroniser(30, 31, trou: true));
    expect(await banc.fil(), ['31', '30']);
    expect(reparation.restants.value, {salonDuFil});
  });

  test('l’historique demandé pendant la réécriture attend sa fin', () async {
    Future<int>? demande;
    var longueur = 0;
    final (banc, _) = await entreLots((b) async {
      b.serveur = (depuis) async {
        longueur = (await b.fil()).length;
        return (messages: <int>[], fin: null, illisibles: false);
      };
      demande = b.salon.requestHistory();
      // Le temps qu'une demande qui n'attendrait pas parte vraiment.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await demande;
    expect(longueur, 12);
    expect(await banc.fil(), repare);
  });

  test('hors ligne, rien n’est effacé et la réparation reprend', () async {
    final (banc, reparation) = await troue();
    banc.serveur = (_) async => throw http.ClientException('hors ligne');
    await reparation.reparer();
    expect(await banc.fil(), ['12', '11', '10', '3', '2', '1']);
    expect(reparation.restants.value, {salonDuFil});

    // Application relancée avant la fin : le salon est toujours à faire.
    final reprise = ReparationFil(banc.client);
    await reprise.preparer();
    expect(reprise.restants.value, {salonDuFil});
    banc.serveur = page;
    await reprise.reparer();
    expect(await banc.fil(), repare);
  });

  test('un message en attente d’envoi n’est pas touché', () async {
    final (banc, reparation) = await troue();
    await banc.base.storeEventUpdate(
      salonDuFil,
      Event(
        status: EventStatus.sending,
        content: {'msgtype': 'm.text', 'body': 'à envoyer'},
        type: EventTypes.Message,
        eventId: EventId('attente-1'),
        senderId: UserId('@moi:serveur'),
        originServerTs: DateTime(2026, 1, 2),
        room: banc.salon,
      ),
      EventUpdateType.timeline,
      banc.client,
    );
    banc.serveur = page;
    await reparation.reparer();
    final attente =
        await banc.base.getEventList(banc.salon, onlySending: true);
    expect([for (final e in attente) e.body], ['à envoyer']);
  });

  test('un message reçu pendant la demande reste en tête', () async {
    final (banc, reparation) = await troue();
    banc.serveur = (depuis) async {
      await banc.synchroniser(13, 13);
      return page(depuis);
    };
    await reparation.reparer();
    expect(await banc.fil(), ['13', ...repare]);
  });

  test('un trou pendant la demande la fait recommencer', () async {
    final (banc, reparation) = await troue();
    banc.serveur = (depuis) async {
      await banc.synchroniser(30, 31, trou: true);
      return page(depuis);
    };
    await reparation.reparer();
    expect(await banc.fil(), ['31', '30']);
    expect(reparation.restants.value, {salonDuFil});
    banc.serveur = (_) async =>
        (messages: [31, 30, 29], fin: 'p29', illisibles: false);
    await reparation.reparer();
    // La synchronisation trouée a rendu un fil continu : rien à y ajouter.
    expect(await banc.fil(), ['31', '30']);
    expect(reparation.restants.value, isEmpty);
  });

  test('une base neuve n’a rien à réparer', () async {
    final banc = await _Banc.redemarre(neuf());
    banc.client.accessToken = null;
    final reparation = ReparationFil(banc.client);
    await reparation.preparer();
    expect(reparation.restants.value, isEmpty);
  });
}

final salonDuFil = RoomId('!salon:serveur');

/// Une réponse de `/messages` : du plus récent au plus ancien.
typedef Page = ({List<int> messages, String? fin, bool illisibles});

MatrixEvent message(int i) => MatrixEvent(
      type: EventTypes.Message,
      content: {'msgtype': 'm.text', 'body': '$i'},
      eventId: EventId('\$e$i'),
      senderId: UserId('@x:serveur'),
      originServerTs: DateTime(2026, 1, 1, 0, i),
      roomId: salonDuFil,
    );

/// Une synchronisation qui pose les messages [de] à [a].
SyncUpdate synchro(int de, int a, {bool trou = false}) => SyncUpdate(
      nextBatch: 's$a',
      rooms: RoomsUpdate(
        join: {
          salonDuFil: JoinedRoomUpdate(
            timeline: TimelineUpdate(
              limited: trou,
              prevBatch: 'p$de',
              events: [for (var i = de; i <= a; i++) message(i)],
            ),
          ),
        },
      ),
    );

class _Banc {
  _Banc(this.base) {
    client = ClientRempart(
      'essai',
      database: base,
      reseau: MockClient((requete) async {
        final page = await serveur(requete.url.queryParameters['from']);
        return http.Response(
          jsonEncode({
            'chunk': [
              for (final i in page.messages)
                if (page.illisibles)
                  message(i).toJson()..['type'] = EventTypes.Encrypted
                else
                  message(i).toJson(),
            ],
            'start': 'x',
            if (page.fin != null) 'end': page.fin,
          }),
          200,
        );
      }),
    )
      ..homeserver = Uri.parse('http://rempart.test')
      ..accessToken = 'jeton';
  }

  /// Trois messages gardés, puis l'application redémarre.
  static Future<_Banc> redemarre(
    Future<DatabaseApi> Function() ouvrir, {
    bool trou = false,
  }) async {
    final avant = _Banc(await ouvrir());
    await avant.synchroniser(1, 3, trou: trou);
    final salon = await avant.base.getSingleRoom(avant.client, salonDuFil);
    await avant.base.close();
    final banc = _Banc(await ouvrir());
    banc.client.rooms.add(
      Room(id: salonDuFil, client: banc.client, prev_batch: salon?.prev_batch),
    );
    addTearDown(banc.base.close);
    return banc;
  }

  final DatabaseApi base;
  late final ClientRempart client;

  /// Ce que le serveur rend à `/messages` depuis un jeton.
  Future<Page> Function(String? depuis) serveur =
      (_) async => throw StateError('pas de serveur');

  Room get salon => client.getRoomById(salonDuFil)!;

  Future<void> synchroniser(int de, int a, {bool trou = false}) =>
      base.transaction(
        () => client.handleSync(synchro(de, a, trou: trou)),
      );

  /// Du plus récent au plus ancien.
  Future<List<String>> fil() async =>
      [for (final e in await base.getEventList(salon)) e.body];
}
