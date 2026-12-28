import 'package:matrix/matrix.dart';

/// Remplace, dans un fil ouvert, la lecture d'une clé qui arrive. `Timeline`
/// écrit le message déchiffré au rang relevé avant l'attente (matrix 21.0.0) :
/// après un envoi annulé ou une synchronisation trouée, il écrasait un voisin,
/// ou levait en pleine transaction. Ici le rang se relève après.
void stabiliserFil(Timeline fil) {
  fil.sessionIdReceivedSub?.cancel();
  fil.sessionIdReceivedSub = fil.room.onSessionKeyReceived.stream.listen(
    (session) => _lire(fil, session),
  );
}

Future<void> _lire(Timeline fil, String session) async {
  final client = fil.room.client;
  final chiffrement = client.encryption;
  if (chiffrement == null || !client.encryptionEnabled) return;
  bool illisible(Event e) =>
      e.type == EventTypes.Encrypted &&
      e.messageType == MessageTypes.BadEncrypted &&
      e.content['session_id'] == session;
  var lu = false;
  await client.database.transaction(() async {
    final aLire = {
      ...fil.events.where(illisible),
      // Réactions et corrections d'un message hors du fil chargé.
      ...fil.aggregatedEvents.values
          .expand((r) => r.values)
          .expand((s) => s)
          .where(illisible),
    };
    for (final ancien in aLire) {
      final clair = await chiffrement.decryptRoomEvent(
        ancien,
        store: true,
        updateType: EventUpdateType.history,
      );
      if (clair.type == EventTypes.Encrypted) continue;
      final i = fil.events.indexWhere((e) => e.eventId == ancien.eventId);
      if (i >= 0) fil.events[i] = clair;
      // ignore: invalid_use_of_internal_member
      fil.addAggregatedEvent(clair);
      lu = true;
    }
  });
  if (lu) fil.onUpdate?.call();
}
