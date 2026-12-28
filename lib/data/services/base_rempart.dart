import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:matrix/matrix.dart';

const _courante = #ecritureRempart;

/// Posée par `ClientRempart` pendant qu'une page d'historique s'écrit.
const remonteeDeLHistorique = #remonteeDeLHistorique;

/// Une écriture de la base, et ce qui attend sa fin.
class _Ecriture {
  final suites = <void Function(bool)>[];
  bool ouverte = true;
}

/// Depuis une écriture de la base : [suite] sera appelée à sa fin, avec vrai
/// si elle a tenu.
void apresLEcriture(void Function(bool ecrite) suite) =>
    (Zone.current[_courante] as _Ecriture?)?.suites.add(suite);

/// Les écritures de la base disent si elles ont tenu : le SDK n'en dit rien,
/// et `ClientRempart` en a besoin pour ses envois.
///
/// Une écriture demandée depuis une autre la rejoint : le SDK 21.0.0 en
/// ouvrait une seconde, et la suite de la première partait hors de son lot.
mixin EcrituresSuivies on MatrixSdkDatabase {
  /// Écritures demandées et pas encore finies.
  int ecrituresEnCours = 0;

  /// La dernière écriture demandée. Le verrou du SDK ne sert pas dans l'ordre
  /// des demandes : une boucle de lectures le reprenait avant celui qui
  /// attendait, et l'ouverture d'une conversation patientait jusqu'à la fin de
  /// la relecture des 37 salons du démarrage (6 s sur le web).
  Future<void>? _file;

  /// Les salons dont la liste est réécrite par lots (`ReparationFil`), et la
  /// fin de chaque réécriture : leur historique attend pour être demandé.
  final reecritures = <RoomId, Future<void>>{};

  @override
  Future<void> transaction(Future<void> Function() action) async {
    final dehors = Zone.current[_courante] as _Ecriture?;
    if (dehors != null && dehors.ouverte) return action();
    final ecriture = _Ecriture();
    var ecrite = false;
    ecrituresEnCours++;
    final avant = _file;
    final fini = Completer<void>();
    _file = fini.future;
    try {
      // `null` quand personne n'est devant : attendre un futur déjà fini le
      // ferait dans la zone qui l'a créé.
      if (avant != null) await avant;
      await runZoned(
        () => super.transaction(action),
        zoneValues: {_courante: ecriture},
      );
      ecrite = true;
    } finally {
      ecrituresEnCours--;
      ecriture.ouverte = false;
      for (final suite in ecriture.suites) {
        suite(ecrite);
      }
      if (identical(_file, fini.future)) _file = null;
      fini.complete();
    }
  }
}

/// La liste gardée d'un fil se lit et s'écrit une opération à la fois
/// (REMPART-115).
///
/// Le SDK 21.0.0 remet en cache ce qu'il vient de lire, même si une écriture
/// y a posé mieux entre-temps : une lecture du fil pendant une synchronisation
/// trouée ranimait l'ancienne liste, et tous les messages du trou sauf les dix
/// derniers ne s'affichaient plus jamais. L'amont l'a corrigé pour SQLite
/// seulement (famedly/matrix-dart-sdk 0be398854f) : à retirer quand une
/// version publiée le corrige aussi pour IndexedDB.
mixin FilSansCourse on EcrituresSuivies {
  Future<T> _aSonTour<T>(Future<T> Function() action) async {
    late T resultat;
    Object? erreur;
    StackTrace? pile;
    await transaction(() async {
      // Une erreur qui sortirait d'ici laisserait au SDK 21.0.0 un lot ouvert,
      // où les écritures suivantes se perdraient.
      try {
        resultat = await action();
      } catch (e, s) {
        erreur = e;
        pile = s;
      }
    });
    if (erreur != null) Error.throwWithStackTrace(erreur!, pile!);
    return resultat;
  }

  @override
  Future<List<Event>> getEventList(
    Room room, {
    int start = 0,
    bool onlySending = false,
    int? limit,
  }) {
    Future<List<Event>> lire() => super.getEventList(
          room,
          start: start,
          onlySending: onlySending,
          limit: limit,
        );
    // La suite d'un fil (`start`) est comptée avant l'attente : la retarder
    // décalerait la page. Sa liste est alors déjà en cache, donc sans course.
    return start == 0
        ? _aSonTour(lire)
        : _suite(room, start: start, onlySending: onlySending, limit: limit);
  }

  /// `Timeline` compte dans [start] les envois en attente, que la liste gardée
  /// n'a pas : autant d'anciens messages étaient sautés (matrix 21.0.0).
  Future<List<Event>> _suite(
    Room room, {
    required int start,
    required bool onlySending,
    int? limit,
  }) async {
    final enAttente = {
      for (final e in await super.getEventList(room, onlySending: true))
        e.eventId,
    };
    final suite = await super.getEventList(
      room,
      start: max(0, start - enAttente.length),
      onlySending: onlySending,
      limit: limit,
    );
    // À zéro, la base les rend à nouveau.
    return suite..removeWhere((e) => enAttente.contains(e.eventId));
  }

  @override
  Future<List<EventId>> getEventIdList(
    Room room, {
    int start = 0,
    bool includeSending = false,
    int? limit,
  }) =>
      _aSonTour(
        () => super.getEventIdList(
          room,
          start: start,
          includeSending: includeSending,
          limit: limit,
        ),
      );

  @override
  Future<Event?> getEventById(EventId eventId, Room room) =>
      _aSonTour(() => super.getEventById(eventId, room));

  @override
  Future<void> storeEventUpdate(
    RoomId roomId,
    StrippedStateEvent event,
    EventUpdateType type,
    Client client,
  ) =>
      _aSonTour(() async {
        // Un ancien message déchiffré après coup (`decryptRoomEvent(store:
        // true)`), sorti de la liste par un trou, s'ajoutait au bout, sous des
        // messages plus récents que lui.
        if (type == EventUpdateType.history &&
            Zone.current[remonteeDeLHistorique] != true &&
            event is MatrixEvent) {
          final gardes = await super.getEventIdList(
            Room(id: roomId, client: client),
          );
          if (!gardes.contains(event.eventId)) return;
        }
        await super.storeEventUpdate(roomId, event, type, client);
      });

  @override
  Future<void> removeEvent(EventId eventId, RoomId roomId) =>
      _aSonTour(() => super.removeEvent(eventId, roomId));

  @override
  Future<void> forgetRoom(RoomId roomId) =>
      _aSonTour(() => super.forgetRoom(roomId));
}

/// Le SDK écrit en base le `prev_batch` de CHAQUE synchronisation, donc un
/// jeton récent : après un redémarrage, l'historique se redemandait depuis le
/// bas du fil, et le serveur rendait page après page des messages déjà connus
/// (REMPART-111). En mémoire, il ne le remplace que s'il y a un trou
/// (`limited`) : la base fait de même.
mixin JetonDePagination on MatrixSdkDatabase {
  @override
  Future<void> storeRoomUpdate(
    RoomId roomId,
    SyncRoomUpdate roomUpdate,
    Event? lastEvent,
    Client client,
  ) async {
    // Seulement un salon déjà rejoint : après un départ puis un retour,
    // l'ancien jeton sauterait ce qui s'est écrit entre les deux.
    final avant = roomUpdate is JoinedRoomUpdate &&
            roomUpdate.timeline?.prevBatch != null &&
            roomUpdate.timeline?.limited != true
        ? await getSingleRoom(client, roomId, loadImportantStates: false)
        : null;
    await super.storeRoomUpdate(roomId, roomUpdate, lastEvent, client);
    final garde = avant?.prev_batch;
    if (avant?.membership == Membership.join && garde != null) {
      await setRoomPrevBatch(garde, roomId, client);
    }
  }
}

/// La base du SDK sur le web (IndexedDB).
class BaseRempartWeb extends MatrixSdkDatabase
    with EcrituresSuivies, FilSansCourse, JetonDePagination {
  BaseRempartWeb(super.name) : super.buildWithoutOpen();
}

/// La base du SDK, avec le cache d'envoi tenu sur le disque.
///
/// Pendant qu'un média part, le SDK garde le fichier sous
/// `cache://file/<transaction>` : c'est ce que l'écho du message affiche, et
/// ce que `Event.sendAgain` relit pour le renvoyer. Ouverte sans dossier de
/// fichiers, la base n'en gardait rien sur téléphone, et une bulle qui
/// chargeait l'image d'un écho poussait le SDK à annuler l'envoi
/// (`Event._getCachedFile`, puis `cancelSend`). Cette annulation simule une
/// rédaction, qui vide le contenu du message, celui-là même qui part : si
/// elle tombe avant le chiffrement, le média part vide (première photo d'un
/// album, le 2026-11-19).
///
/// Ce cache a d'abord vécu en mémoire. Un média en attente du réseau doit
/// pourtant retrouver son fichier après un redémarrage, sans quoi
/// `sendAgain` le supprime (`FileNoLongerInCacheException`) : il vit donc
/// dans [dossier], à côté de la base, que ni les sauvegardes d'Android ni
/// iCloud n'emportent. Le SDK efface chaque fichier une fois le message
/// parti ; les médias reçus ne sont toujours pas gardés.
class BaseRempart extends MatrixSdkDatabase
    with EcrituresSuivies, FilSansCourse, JetonDePagination {
  BaseRempart(super.name, {required this.dossier, super.database})
      : super.buildWithoutOpen();

  final Directory dossier;

  /// Le fichier d'un envoi : `file`, `thumbnail` (ceux du SDK) ou `fichier`
  /// (un document envoyé en flux, voir `MatrixService`).
  File fichierEnvoi(String sorte, String txid) => File(
        '${dossier.path}/${sorte}_'
        '${txid.replaceAll(RegExp('[^A-Za-z0-9._-]'), '_')}',
      );

  File _fichier(Uri uri) => fichierEnvoi(uri.host, uri.pathSegments.join());

  @override
  Future<void> storeFile(Uri mxcUri, Uint8List bytes, int time) async {
    if (mxcUri.scheme != 'cache') return super.storeFile(mxcUri, bytes, time);
    await dossier.create(recursive: true);
    await _fichier(mxcUri).writeAsBytes(bytes, flush: true);
  }

  @override
  Future<Uint8List?> getFile(Uri mxcUri) async {
    if (mxcUri.scheme != 'cache') return super.getFile(mxcUri);
    final fichier = _fichier(mxcUri);
    return await fichier.exists() ? fichier.readAsBytes() : null;
  }

  @override
  Future<bool> deleteFile(Uri mxcUri) async {
    if (mxcUri.scheme != 'cache') return super.deleteFile(mxcUri);
    final fichier = _fichier(mxcUri);
    if (!await fichier.exists()) return false;
    await fichier.delete();
    return true;
  }

  /// Efface les fichiers des envois qui ne sont plus en attente : un message
  /// supprimé avant d'être parti (`cancelSend`) laisse le sien derrière lui.
  Future<void> garderSeulement(Set<String> transactions) async {
    if (!await dossier.exists()) return;
    final gardes = {
      for (final txid in transactions)
        for (final sorte in const ['file', 'thumbnail', 'fichier'])
          fichierEnvoi(sorte, txid).path,
    };
    await for (final entree in dossier.list()) {
      if (entree is File && !gardes.contains(entree.path)) {
        await entree.delete();
      }
    }
  }
}
