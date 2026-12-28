import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart';

import 'base_rempart.dart';

/// Répare une fois les fils troués avant la correction de REMPART-115.
///
/// Rien ne dit où est un trou : le serveur est parcouru depuis la fin du
/// salon jusqu'au plus ancien message gardé, et ce qui manque est remis à sa
/// place. Rien n'est retiré : un message que le serveur n'a plus (durée de
/// garde, purge) ou que cet appareil est seul à savoir lire reste tel quel.
/// Un fil intact n'est pas réécrit.
///
/// Seuls changent la liste gardée et son jeton de pagination : ni les clés, ni
/// la session, ni les messages en attente d'envoi.
///
/// Les salons restant à faire sont notés en base : une application coupée en
/// route reprend, et un salon ne se répare qu'une fois. Hors ligne, rien n'est
/// touché.
class ReparationFil {
  ReparationFil(this.client);

  final Client client;

  static const _cle = 'fils_a_reparer';
  static const _cleEnCours = 'fil_en_reecriture';
  static const _page = 100;

  /// Événements réinscrits par validation, voir [_reecrire].
  @visibleForTesting
  int lot = 100;

  @visibleForTesting
  Future<void> Function()? entreDeuxLots;

  /// Les salons pas encore réparés : un message peut y manquer.
  final restants = ValueNotifier<Set<RoomId>>(const {});

  /// Ceux dont le fil vient d'être complété : un écran ouvert est à relire.
  final completes = <RoomId>{};

  Future<void>? _enCours;
  RoomId? _dAbord;

  /// Dresse la liste au premier lancement, la relit ensuite. Une base sans
  /// session n'a rien à réparer.
  Future<void> preparer() async {
    await _restaurer();
    final note = await client.database.getCustomCacheObject(_cle);
    if (note == null) {
      await _noter({
        if (client.isLogged())
          for (final salon in client.rooms)
            if (salon.membership == Membership.join) salon.id,
      });
      return;
    }
    restants.value = {
      for (final id in note.content['salons'] as List? ?? const [])
        RoomId(id as String),
    };
  }

  /// Plus rien à réparer : session neuve, ou base vidée puis resynchronisée.
  Future<void> oublier() async {
    await client.database.cacheCustomObject(_cleEnCours, {});
    await _noter(const {});
  }

  Future<void> _noter(Set<RoomId> salons) async {
    await client.database.cacheCustomObject(_cle, {
      'salons': [for (final id in salons) '$id'],
    });
    restants.value = salons;
  }

  /// Répare les salons restants un par un, [dAbord] en premier. À rappeler
  /// après une coupure : ce qui n'a pas pu l'être reste noté.
  Future<void> reparer({RoomId? dAbord}) {
    if (dAbord != null) _dAbord = dAbord;
    return _enCours ??= _toutReparer().whenComplete(() => _enCours = null);
  }

  Future<void> _toutReparer() async {
    try {
      await _restaurer();
    } catch (e) {
      debugPrint('Réparation du fil remise à plus tard: $e');
      return;
    }
    final vus = <RoomId>{};
    while (client.isLogged()) {
      final aFaire = restants.value.difference(vus);
      if (aFaire.isEmpty) return;
      final id = aFaire.contains(_dAbord) ? _dAbord! : aFaire.first;
      vus.add(id);
      final salon = client.getRoomById(id);
      try {
        if (salon != null && salon.membership == Membership.join) {
          await _reparerSalon(salon);
        } else {
          await _fait(id);
        }
      } on MatrixException catch (e) {
        // Le serveur ne le montre plus : rien à réparer chez nous.
        if (e.error != MatrixError.M_FORBIDDEN &&
            e.error != MatrixError.M_NOT_FOUND) {
          return;
        }
        await _fait(id);
      } catch (e) {
        debugPrint('Réparation du fil remise à plus tard: $e');
        return;
      }
    }
  }

  Future<void> _reparerSalon(Room salon) async {
    final base = client.database;
    final jeton = salon.prev_batch;
    final gardes = await base.getEventIdList(salon);
    // Rien de gardé : la suite se demandera à l'ouverture de la conversation.
    if (gardes.isEmpty) return _fait(salon.id);
    final plusVieux =
        (await base.getEventById(gardes.last, salon))?.originServerTs;
    final (recus, fin) = await _relire(salon, gardes, plusVieux);

    Future<List<EventId>?> ordre() async {
      final actuels = await base.getEventIdList(salon);
      final connus = actuels.toSet();
      // Ce que le serveur rend d'antérieur au plus ancien gardé ne manque
      // pas : il se demande en remontant le fil.
      final troue = recus.any(
        (e) =>
            !connus.contains(e.eventId) &&
            (plusVieux == null || !e.originServerTs.isBefore(plusVieux)),
      );
      if (!troue) return null;
      // La liste d'avant est notée jusqu'à la fin, pour [_restaurer].
      await base.cacheCustomObject(_cleEnCours, {
        'salon': '${salon.id}',
        'jeton': jeton,
        'gardes': [for (final id in actuels) '$id'],
      });
      // Ce que le serveur ne rend pas se range à sa date parmi le reste.
      final duServeur = {for (final e in recus) e.eventId};
      final seuls = await _gardes(
        salon,
        actuels.where((id) => !duServeur.contains(id)),
      );
      return _ranger(recus, seuls);
    }

    final ecrits = await _reecrire(
      salon,
      jeton,
      ordre,
      {for (final e in recus) e.eventId: e},
    );
    // Une synchronisation trouée est passée : ce qui vient d'être lu ne
    // rejoint plus le fil gardé, ce sera pour la prochaine fois.
    if (ecrits == null) return;
    await _seul(() async {
      if (ecrits) {
        // ignore: invalid_use_of_internal_member
        salon.prev_batch = fin;
        await base.setRoomPrevBatch(fin, salon.id, client);
        await base.cacheCustomObject(_cleEnCours, {});
        completes.add(salon.id);
      }
      await _fait(salon.id);
    });
  }

  /// Une écriture, où les événements anciens sont admis dans le fil.
  Future<void> _seul(Future<void> Function() action) =>
      client.database.transaction(
        () => runZoned(action, zoneValues: {remonteeDeLHistorique: true}),
      );

  Future<void> _fait(RoomId salon) => _noter({...restants.value}..remove(salon));

  /// Les événements du serveur, du plus récent jusqu'au plus ancien de
  /// [gardes], et le jeton qui remonte au-delà (`null` au début du salon).
  Future<(List<MatrixEvent>, String?)> _relire(
    Room salon,
    List<EventId> gardes,
    DateTime? plusVieux,
  ) async {
    final aRetrouver = gardes.toSet();
    final recus = <MatrixEvent>[];
    final filtre = jsonEncode(StateFilter(lazyLoadMembers: true).toJson());
    String? depuis;
    var pagesVides = 0;
    while (true) {
      final page = await client.getRoomEvents(
        salon.id,
        Direction.b,
        from: depuis,
        limit: _page,
        filter: filtre,
      );
      recus.addAll(page.chunk);
      aRetrouver.removeAll(page.chunk.map((e) => e.eventId));
      pagesVides = page.chunk.isEmpty ? pagesVides + 1 : 0;
      final fini = page.end == null || page.end == depuis || pagesVides >= 10;
      depuis = page.end;
      // Le serveur n'a plus certains des gardés : inutile de remonter plus
      // haut que le plus ancien d'entre eux.
      final depasse = plusVieux != null &&
          page.chunk.isNotEmpty &&
          page.chunk.last.originServerTs.isBefore(plusVieux);
      if (fini || depasse || aRetrouver.isEmpty) return (recus, page.end);
    }
  }

  /// Après une réécriture coupée, remet ce qui n'avait pas été réinscrit, sans
  /// réseau. Sauf si une synchronisation trouée est passée depuis : la liste
  /// d'avant, recollée aux nouveaux messages, referait un trou.
  Future<void> _restaurer() async {
    final base = client.database;
    final note = (await base.getCustomCacheObject(_cleEnCours))?.content;
    final id = note?['salon'] as String?;
    if (note == null || id == null) return;
    final salon = client.getRoomById(RoomId(id));
    if (salon != null) {
      await _reecrire(salon, note['jeton'] as String?, () async {
        final actuels = await base.getEventIdList(salon);
        final perdus = [
          for (final id in note['gardes']! as List) EventId(id as String),
        ]..removeWhere(actuels.toSet().contains);
        if (perdus.isEmpty) return null;
        return _ranger(
          await _gardes(salon, actuels),
          await _gardes(salon, perdus),
        );
      });
    }
    await base.cacheCustomObject(_cleEnCours, {});
  }

  Future<List<Event>> _gardes(Room salon, Iterable<EventId> ids) async => [
        for (final id in ids)
          await client.database.getEventById(id, salon),
      ].nonNulls.toList();

  /// [ajouts] rangés à leur date parmi [liste], dont l'ordre ne change pas.
  /// Les deux vont du plus récent au plus ancien.
  static List<EventId> _ranger(
    List<MatrixEvent> liste,
    List<MatrixEvent> ajouts,
  ) {
    var i = 0;
    final ordre = <EventId>[];
    for (final e in liste) {
      while (i < ajouts.length &&
          !ajouts[i].originServerTs.isBefore(e.originServerTs)) {
        ordre.add(ajouts[i++].eventId);
      }
      ordre.add(e.eventId);
    }
    return ordre..addAll(ajouts.skip(i).map((e) => e.eventId));
  }

  /// Vide la liste et la remplit dans l'ordre que rend [ordre], établi dans la
  /// même écriture que le vidage. Rend faux s'il n'y avait rien à écrire,
  /// `null` si une synchronisation trouée est passée depuis [jeton].
  ///
  /// Une écriture par lot : dans une seule, le SDK garde autant de copies de la
  /// liste qu'elle a d'événements (1 Go pour 6 000), et les réserver toutes à
  /// la suite faisait attendre 14 s l'ouverture d'une autre conversation. Entre
  /// deux lots, la liste en a les plus récents.
  // ponytail: le temps reste en n² (12 s pour 5 400 sur émulateur), une fois,
  // et seulement pour un fil troué.
  Future<bool?> _reecrire(
    Room salon,
    String? jeton,
    Future<List<EventId>?> Function() ordre, [
    Map<EventId, MatrixEvent> recus = const {},
  ]) async {
    final base = client.database;
    final reecritures = (base as EcrituresSuivies).reecritures;
    final fini = Completer<void>();
    reecritures[salon.id] = fini.future;
    try {
      List<EventId>? cible;
      var depasse = false;
      var i = 0;
      do {
        if (i > 0) await entreDeuxLots?.call();
        await _seul(() async {
          // Le salon quitté ou le compte fermé entre-temps arrêtent aussi.
          depasse = salon.prev_batch != jeton ||
              !identical(client.getRoomById(salon.id), salon);
          if (depasse) return;
          if (i == 0) {
            cible = await ordre();
            if (cible == null) return;
            await base.deleteTimelineForRoom(salon.id);
          }
          for (final id in cible!.skip(i).take(lot)) {
            // La version gardée d'abord : déjà déchiffrée, elle reste lisible.
            var message = await base.getEventById(id, salon);
            if (message == null) {
              final recu = recus[id];
              if (recu == null) continue;
              message = Event.fromMatrixEvent(recu, salon);
              final chiffrement = client.encryption;
              if (message.type == EventTypes.Encrypted && chiffrement != null) {
                message = await chiffrement.decryptRoomEvent(message);
              }
            }
            await base.storeEventUpdate(
              salon.id,
              message,
              EventUpdateType.history,
              client,
            );
          }
        });
        i += lot;
      } while (!depasse && cible != null && i < cible!.length);
      return depasse ? null : cible != null;
    } finally {
      unawaited(reecritures.remove(salon.id));
      fini.complete();
    }
  }
}
