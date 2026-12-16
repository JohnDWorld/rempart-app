import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';

/// Combien de temps un message attend le réseau avant d'être déclaré en échec.
///
/// Le SDK abandonne par défaut au bout d'une minute : un message écrit dans
/// le métro passait en échec, sans moyen de le relancer, et ne repartait pas
/// au retour du réseau (relevé par John le 2026-12-16). Pendant ce délai, le
/// SDK retente chaque seconde, dans l'ordre de la file du salon, sous le même
/// identifiant de transaction : le serveur ne garde qu'un exemplaire. Une
/// semaine, et non l'infini, pour qu'un message resté coincé finisse par
/// proposer « Réessayer » plutôt que d'attendre pour toujours.
const delaiEnvoi = Duration(days: 7);

/// Vrai pour une panne de réseau, qu'il suffit d'attendre.
///
/// Tout le reste est un refus définitif (le serveur a répondu non, le
/// fichier est trop lourd, il a disparu du disque) : attendre ne servirait
/// à rien, il faut le dire. La liste est fermée exprès : une erreur de
/// fichier (`FileSystemException`) est aussi une `IOException`, et la prendre
/// pour une coupure ferait attendre une semaine un envoi qui ne partira
/// jamais.
bool estUnePanneReseau(Object e) =>
    e is SocketException ||
    e is HttpException ||
    e is HandshakeException ||
    e is TimeoutException ||
    e is http.ClientException;

/// Les messages à renvoyer au démarrage, dans l'ordre où ils ont été écrits.
///
/// Ce sont les miens restés « en attente » quand l'application s'est
/// arrêtée : le SDK les garde en base, mais plus personne ne les envoie.
/// Ceux qu'il est déjà en train d'envoyer ([enCours], sa file) n'y sont pas,
/// ni ceux en échec, qui attendent un « Réessayer ».
List<Event> aReprendre(
  Iterable<Event> enAttente, {
  required String moi,
  required Iterable<String> enCours,
}) {
  final file = enCours.toSet();
  return [
    for (final e in enAttente)
      if (e.senderId == moi &&
          e.status.isSending &&
          !file.contains(e.transactionId ?? e.eventId))
        e,
  ]..sort((a, b) {
      final (msA, nA) = _ecritLe(a);
      final (msB, nB) = _ecritLe(b);
      return msA != msB ? msA.compareTo(msB) : nA.compareTo(nB);
    });
}

/// Quand le message a été écrit, lu dans sa transaction
/// (`nom-compteur-millisecondes`, `Client.generateUniqueTransactionId`).
/// Pas son heure : le SDK la réécrit à chaque tentative, et deux messages
/// repris après un second redémarrage partaient à l'envers (vu à l'essai).
(int, int) _ecritLe(Event e) {
  final morceaux = (e.transactionId ?? e.eventId).split('-');
  final n = morceaux.length < 3
      ? null
      : int.tryParse(morceaux[morceaux.length - 2]);
  final ms = morceaux.length < 3 ? null : int.tryParse(morceaux.last);
  return (ms ?? e.originServerTs.millisecondsSinceEpoch, n ?? 0);
}

/// Le même message, marqué en échec : `Event.sendAgain` ne renvoie que ceux-là.
Event enEchec(Event e) => Event.fromJson(
      {
        ...e.toJson(),
        'status': EventStatus.error.intValue,
        'unsigned': {
          ...?e.unsigned,
          messageSendingStatusKey: EventStatus.error.intValue,
        },
      },
      e.room,
    );
