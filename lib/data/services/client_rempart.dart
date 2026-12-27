import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';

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
    if (annules.contains(txnId)) throw EnvoiAnnule();
    final salon = getRoomById(roomId);
    if (!envoiAdmis(salonChiffre: salon?.encrypted ?? false, type: eventType)) {
      Logs().e('Envoi en clair refusé dans un salon chiffré ($eventType)');
      throw ChiffrementIndisponible();
    }
    return super.sendMessage(roomId, eventType, txnId, body);
  }

  /// Les fausses synchronisations du SDK (écho d'un envoi, échec, succès)
  /// passent par ici ; celle d'un message annulé le ferait réapparaître.
  /// La vraie synchronisation, elle, ne passe pas par cette méthode.
  @override
  Future<void> handleSync(SyncUpdate sync, {Direction? direction}) async {
    if (annules.isNotEmpty) {
      final messages = [
        for (final salon in sync.rooms?.join?.values ?? <JoinedRoomUpdate>[])
          ...?salon.timeline?.events,
      ];
      if (messages.isNotEmpty &&
          messages.every(
            (m) => annules.contains(m.unsigned?['transaction_id']),
          )) {
        return;
      }
    }
    return super.handleSync(sync, direction: direction);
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
