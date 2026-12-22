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
  }) : super(formatLocalpart: false);

  /// Transactions des messages supprimés avant d'être partis.
  ///
  /// Le SDK ne sait pas annuler un envoi : sa boucle retente un message en
  /// attente même retiré de la base (`Event.cancelSend`), puis le remet dans
  /// le fil, envoyé ou en échec. Avec un délai d'une semaine (`delaiEnvoi`),
  /// un message supprimé hors ligne partait au retour du réseau. Il est donc
  /// refusé au point de passage de tout envoi, et ses mises à jour locales
  /// sont écartées.
  final Set<String> annules = {};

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
