import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';

import 'base_rempart.dart';

/// Le chiffrement de bout en bout ne tourne pas sur cet appareil.
///
/// Sous-classe de [MatrixException] à dessein : le SDK marque alors le message
/// en échec aussitôt. Toute autre exception, il la prendrait pour une panne
/// passagère et réessaierait chaque seconde pendant une minute.
class ChiffrementIndisponible extends MatrixException {
  ChiffrementIndisponible()
      : super.fromJson({
          'errcode': 'FR_REMPART_CHIFFREMENT_INDISPONIBLE',
          'error': _message,
        });

  static const _message = "le chiffrement n'est pas disponible sur cet "
      'appareil. Relancez Rempart, puis réessayez.';

  @override
  String toString() => _message;
}

/// Ce type d'événement peut-il partir tel quel dans ce salon ?
///
/// Dans un salon chiffré, seul passe ce que le protocole laisse en clair de
/// toute façon : l'événement chiffré lui-même, et la réaction, faite d'une
/// seule relation (le SDK ne la chiffre jamais).
bool envoiAdmis({required bool salonChiffre, required String type}) =>
    !salonChiffre ||
    type == EventTypes.Encrypted ||
    type == EventTypes.Reaction;

/// Client Matrix qui refuse d'écrire en clair dans un salon chiffré.
///
/// Le SDK ne chiffre un message que si le chiffrement tourne sur l'appareil
/// (`encrypted && client.encryptionEnabled`, dans `Room._sendContent`) : si
/// vodozemac n'a pas démarré, il envoie le message EN CLAIR dans le salon
/// chiffré, sans un mot. Le serveur lit alors ce que l'interface présente
/// comme chiffré. Tout message passe par [sendMessage], y compris ceux que le
/// SDK renvoie de lui-même après une coupure : c'est donc ici, et nulle part
/// ailleurs, que le refus est sûr d'être appliqué.
///
/// Les pièces jointes échappent à ce verrou : le SDK téléverse le fichier
/// AVANT d'envoyer le message qui le décrit. `MatrixService` les arrête donc
/// en amont.
///
/// Il n'« embellit » pas non plus les identifiants (`formatLocalpart: false`) :
/// sans nom connu, le SDK changeait `u_ae9db…` en `U Ae9db…`, forme que rien
/// ne reconnaissait plus comme un identifiant (voir `estUnIdentifiant`).
class ClientRempart extends Client {
  ClientRempart(
    super.clientName, {
    required super.database,
    super.verificationMethods,
    super.sendTimelineEventTimeout,
    super.customImageResizer,
    this.attenteConfirmation = const Duration(seconds: 5),
    http.Client? reseau,
  }) : super(
          formatLocalpart: false,
          httpClient: _EnvoiBorne(reseau ?? http.Client()),
        );

  /// Ce qu'on laisse passer avant de redemander au serveur, après un refus.
  final Duration attenteConfirmation;

  /// Transactions des messages supprimés avant d'être partis.
  ///
  /// Le SDK ne sait pas annuler un envoi : sa boucle retente un message en
  /// attente même retiré de la base (`Event.cancelSend`), puis le remet dans
  /// le fil, envoyé ou en échec. Avec un délai d'une semaine (`delaiEnvoi`),
  /// un message supprimé hors ligne partait au retour du réseau. Il est donc
  /// refusé au point de passage de tout envoi, et ses mises à jour locales
  /// sont écartées.
  final Set<String> annules = {};

  /// Transactions que le serveur a acceptées : une erreur levée ensuite (base
  /// en panne) ne doit pas faire rendre leur texte à la saisie.
  final Set<String> partis = {};

  /// Transactions dont l'écho est écrit sur le disque. Une écriture figée ne
  /// lève rien : c'est à leur absence qu'on la voit.
  final Set<String> ecrits = {};

  /// Le tour pris dans la file d'envoi du salon par chaque transaction.
  final _tours = <String, (Room, Completer<Object?>)>{};

  /// Le SDK (21.0.0, et sa branche principale au 25/12/2026) ne libère pas son
  /// tour quand l'écriture qui suit l'envoi, ou le refus, lève : les messages
  /// suivants du salon attendaient jusqu'au redémarrage. Libéré ici à sa
  /// place ; l'erreur remonte ensuite, le SDK ne reprendra pas la main.
  void _apresEcriture(String txid, bool ecrite) {
    final pris = _tours.remove(txid);
    if (ecrite) {
      ecrits.add(txid);
      return;
    }
    if (pris == null) return; // Rien n'était parti : aucun tour pris.
    final (salon, tour) = pris;
    // La file n'est publique que « pour les tests » : le SDK n'a pas d'autre
    // porte.
    // ignore: invalid_use_of_visible_for_testing_member
    if (salon.sendingQueue.remove(tour)) {
      salon.sendingQueueEventsByTxId.remove(txid);
      tour.complete();
    }
  }

  /// Un message dont l'envoi a levé et dont le texte est rendu à la saisie :
  /// plus rien ne doit le renvoyer, et sa bulle s'en va.
  Future<void> abandonner(Room salon, String txid) async {
    annules.add(txid);
    final bulle = Event(
      type: EventTypes.Message,
      content: {},
      room: salon,
      eventId: EventId(txid),
      senderId: userID!,
      originServerTs: DateTime.now(),
      status: EventStatus.error,
    );
    try {
      await bulle.cancelSend();
    } catch (_) {
      // La base est peut-être justement en panne : la bulle part quand même.
      onCancelSendEvent.add(bulle.eventId);
    }
  }

  /// Quand la base a été vidée pour la dernière fois (déconnexion, retrait).
  int _videeLe = 0;

  /// Ce message ne doit plus partir : supprimé avant son envoi, ou écrit avant
  /// la dernière déconnexion. La boucle d'envoi du SDK survit à celle-ci et
  /// retente une semaine : au compte suivant, sur le même client, le message
  /// partait sous son nom, ou faisait apparaître chez lui le salon et le texte
  /// du précédent. L'instant d'écriture se lit dans la transaction.
  bool estAnnule(Object? txid) {
    if (annules.contains(txid)) return true;
    final ecritLe = int.tryParse('$txid'.split('-').last);
    return ecritLe != null && ecritLe <= _videeLe;
  }

  /// Le serveur a refusé le jeton, deux fois : cet appareil a été retiré.
  /// Vrai dès avant que la base soit vidée, pour que rien ne rouvre une
  /// session entre-temps ; l'application le remet à faux une fois déconnectée.
  bool sessionRetiree = false;

  /// Appelé après la vidange qui suit ce refus.
  void Function()? surSessionRetiree;

  bool _deconnexionVoulue = false;

  @override
  Future<void> logout() async {
    _deconnexionVoulue = true;
    try {
      await super.logout();
    } finally {
      _deconnexionVoulue = false;
    }
  }

  @override
  Future<void> clear({
    SessionClearReason reason = SessionClearReason.unspecified,
  }) async {
    var retiree = false;
    if (reason == SessionClearReason.unknownToken && !_deconnexionVoulue) {
      // Rien n'est vidé sur un seul refus : la synchronisation reprend, et
      // redemandera s'il persiste.
      if (!await _refusConfirme()) return;
      retiree = true;
    }
    if (retiree) sessionRetiree = true;
    _videeLe = DateTime.now().millisecondsSinceEpoch;
    await super.clear(reason: reason);
    if (retiree) surSessionRetiree?.call();
  }

  /// Redemande au serveur à qui est ce jeton. Seul un second `M_UNKNOWN_TOKEN`
  /// sans `soft_logout` compte : une coupure ou un serveur qui redémarre ne
  /// doivent pas déconnecter. Une base du serveur restaurée d'avant
  /// l'ouverture de la session, elle, répond exactement comme un retrait.
  Future<bool> _refusConfirme() async {
    await Future<void>.delayed(attenteConfirmation);
    if (!isLogged()) return false;
    try {
      await getTokenOwner();
      return false;
    } on MatrixException catch (e) {
      return e.error == MatrixError.M_UNKNOWN_TOKEN &&
          e.raw['soft_logout'] != true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<EventId> sendMessage(
    RoomId roomId,
    String eventType,
    String txnId,
    Map<String, Object?> body,
  ) async {
    if (estAnnule(txnId)) throw EnvoiAnnule();
    final salon = getRoomById(roomId);
    if (!envoiAdmis(salonChiffre: salon?.encrypted ?? false, type: eventType)) {
      Logs().e('Envoi en clair refusé dans un salon chiffré ($eventType)');
      throw ChiffrementIndisponible();
    }
    // Seul le premier de la file envoie : ce tour est celui de [txnId].
    // ignore: invalid_use_of_visible_for_testing_member
    final tour = salon?.sendingQueue.firstOrNull;
    if (salon != null && tour != null) _tours[txnId] = (salon, tour);
    final id = await super.sendMessage(roomId, eventType, txnId, body);
    partis.add(txnId);
    return id;
  }

  /// Les fausses synchronisations du SDK (écho d'un envoi, échec, succès)
  /// passent par ici ; celle d'un message annulé le ferait réapparaître.
  /// La vraie synchronisation, elle, ne passe pas par cette méthode.
  @override
  Future<void> handleSync(SyncUpdate sync, {Direction? direction}) async {
    // La fausse synchronisation d'un envoi n'a pas de `nextBatch`.
    if (sync.nextBatch.isEmpty) {
      for (final salon in sync.rooms?.join?.values ?? <JoinedRoomUpdate>[]) {
        for (final m in salon.timeline?.events ?? <MatrixEvent>[]) {
          final txid = m.unsigned?['transaction_id'];
          if (txid is String) {
            apresLEcriture((ecrite) => _apresEcriture(txid, ecrite));
          }
        }
      }
    }
    if (annules.isNotEmpty || _videeLe > 0) {
      final messages = [
        for (final salon in sync.rooms?.join?.values ?? <JoinedRoomUpdate>[])
          ...?salon.timeline?.events,
      ];
      if (messages.isNotEmpty &&
          messages.every(
            (m) => estAnnule(m.unsigned?['transaction_id']),
          )) {
        return;
      }
    }
    if (direction == Direction.b) {
      return runZoned(
        () => super.handleSync(sync, direction: direction),
        zoneValues: {remonteeDeLHistorique: true},
      );
    }
    return super.handleSync(sync, direction: direction);
  }

  /// `Room.requestHistory` lit son jeton, attend la page, puis la colle au
  /// bout du fil et garde le jeton qu'elle rend. Si une synchronisation trouée
  /// passait entre-temps, l'ancienne page se rangeait sous les nouveaux
  /// messages et ceux d'entre-deux n'étaient plus jamais demandés
  /// (REMPART-115). La page est alors redemandée depuis le nouveau jeton.
  @override
  Future<GetRoomEventsResponse> getRoomEvents(
    RoomId roomId,
    Direction dir, {
    String? from,
    String? to,
    int? limit,
    String? filter,
  }) async {
    final suiteDuFil = dir == Direction.b &&
        from != null &&
        from == getRoomById(roomId)?.prev_batch;
    final base = database;
    // Ajoutée au bout d'une liste à moitié réécrite, la page s'y glisserait
    // au milieu.
    if (suiteDuFil && base is EcrituresSuivies) {
      await base.reecritures[roomId];
    }
    final page = await super.getRoomEvents(
      roomId,
      dir,
      from: from,
      to: to,
      limit: limit,
      filter: filter,
    );
    if (!suiteDuFil) return page;
    // La synchronisation en cours d'écriture peut être celle qui troue le fil.
    if (base is EcrituresSuivies) {
      while (base.ecrituresEnCours > 0) {
        await base.transaction(() async {});
      }
    }
    final jeton = getRoomById(roomId)?.prev_batch;
    if (jeton == null || jeton == from) return page;
    return getRoomEvents(
      roomId,
      dir,
      from: jeton,
      to: to,
      limit: limit,
      filter: filter,
    );
  }
}

/// Le SDK ne borne que la lecture d'une réponse. Sur une connexion figée, un
/// téléversement n'aboutissait donc jamais : « Préparation » sans fin, et la
/// file du salon bloquée derrière. Il échoue ici après une minute plus le temps
/// du fichier à 20 Ko/s, et le SDK le retente comme une coupure.
class _EnvoiBorne extends http.BaseClient {
  _EnvoiBorne(this._reseau);

  final http.Client _reseau;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final reponse = _reseau.send(request);
    if (request is! http.Request ||
        !request.url.path.endsWith('/_matrix/media/v3/upload')) {
      return reponse;
    }
    return reponse.timeout(
      Duration(seconds: 60 + request.bodyBytes.length ~/ 20000),
    );
  }

  @override
  void close() => _reseau.close();
}

/// Un message supprimé avant d'être parti : refusé comme le ferait le
/// serveur, pour que le SDK arrête de le retenter.
class EnvoiAnnule extends MatrixException {
  EnvoiAnnule()
      : super.fromJson({
          'errcode': 'FR_REMPART_ENVOI_ANNULE',
          'error': 'message supprimé avant son envoi',
        });
}

/// Client d'une tâche d'arrière-plan (push, bouton d'une notification), monté
/// sur la base de l'application : il ne la vide ni ne la supprime jamais.
///
/// Quand `init` échoue, le SDK appelle `clear` (raison `initFailed`), qui vide
/// la base, et la supprime si la vidange échoue. Il fait de même quand le
/// serveur refuse le jeton. Pour l'application, c'est une déconnexion voulue.
/// Pour un client réveillé par un push, une erreur pendant `init` (compte de
/// chiffrement illisible, donnée inattendue en base) effaçait la session de
/// l'appareil et ses clés locales, application fermée, sans que personne
/// l'ait demandé. Rejoué avec le SDK 20 et un vrai SQLite : session effacée par
/// `Client`, intacte par ce client. Toujours là en 21.0.0 (REMPART-60). La
/// décision revient à l'application, à son prochain démarrage.
class ClientEphemere extends ClientRempart {
  ClientEphemere(
    super.clientName, {
    required super.database,
    super.sendTimelineEventTimeout,
  });

  @override
  Future<void> clear({
    SessionClearReason reason = SessionClearReason.unspecified,
  }) async {
    Logs().w("Client éphémère : base de l'application laissée intacte ($reason)");
    await abortSync();
  }
}
