import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as flutter_vod;
import 'package:matrix/matrix.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import '../../core/constants/matrix_constants.dart';
import '../../core/utils/apercu_notification.dart';
import '../../core/utils/demandes.dart';
import '../models/matrix_extensions.dart';
import 'base_rempart.dart';
import 'client_rempart.dart';
import 'vocal_notification.dart';

/// Va chercher le contenu réel d'un message annoncé par un push.
///
/// Le push ne transporte qu'un identifiant d'événement : le pusher est déclaré
/// en `event_id_only`, et de toute façon le serveur ne peut rien dire d'un
/// message chiffré, dont il n'a pas les clés. Le texte n'existe donc nulle part
/// ailleurs que sur cet appareil, et c'est ici qu'on le reconstitue.
///
/// Appelée depuis l'isolate d'arrière-plan, sans application vivante autour :
/// tout ce dont le SDK a besoin (vodozemac, la base locale, le client) est
/// remonté puis refermé le temps d'un message.
///
/// Rend `null` dès que quoi que ce soit manque, et c'est le cas normal, pas
/// l'exception : session Megolm absente, base verrouillée par l'application au
/// premier plan, serveur injoignable, message déjà lu. L'appelant retombe alors
/// sur l'avis neutre, qui reste une notification correcte.
/// Client Matrix monté le temps d'une tâche d'arrière-plan (push, bouton
/// d'une notification), sur la base de l'application, à refermer par
/// `dispose`. À n'ouvrir que si l'application ne tourne pas
/// (`PresenceIsolate.applicationVivante`) : deux clients sur la même base se
/// disputent son verrou.
///
/// `ClientEphemere`, donc `ClientRempart` comme l'application : il ne vide
/// jamais la base quand quelque chose échoue, refuse d'écrire en clair dans un
/// salon chiffré, et ne transforme pas un identifiant en nom « embelli »
/// (`U Ae9db…`), qui partait en titre de notification.
Future<ClientEphemere> clientEphemere() async {
  // vodozemac AVANT le client : sans lui, `Client.init` laisse le module de
  // chiffrement à null, et rien ne se déchiffre ni ne se chiffre.
  if (!vod.isInitialized()) {
    await flutter_vod.init();
  }
  final dossier = await getApplicationDocumentsDirectory();
  final base = await openDatabase(
    '${dossier.path}/${MatrixConstants.applicationName}.db',
  );
  // La base de l'application, et non celle du SDK seule : cette
  // synchronisation aussi écrirait un jeton de pagination récent.
  final matrixDb = BaseRempart(
    MatrixConstants.applicationName,
    dossier: Directory('${dossier.path}/envois'),
    database: base,
  );
  await matrixDb.open();
  return ClientEphemere(
    MatrixConstants.applicationName,
    database: matrixDb,
    // Une minute par défaut : bien plus que ce qu'Android laisse à une
    // application réveillée en arrière-plan avant de geler son processus.
    // Une réponse sans réseau restait alors en suspens, sans l'avis d'échec
    // qui permet de la renvoyer (vu à l'essai, gel au bout de 40 s).
    sendTimelineEventTimeout: const Duration(seconds: 20),
  )
    // `init` lance une synchronisation, et sans avis contraire le serveur y
    // lit « en ligne » : chaque message reçu application fermée affichait
    // son destinataire en ligne. Hors ligne n'y change pas la présence.
    ..syncPresence = PresenceType.offline;
}

/// Rendu par [apercuDuPush] pour un message déjà lu sur un autre appareil, un
/// appareil déconnecté ou une réaction à taire : rien à afficher, pas même
/// l'avis neutre.
const dejaLu = ApercuNotification(titre: '', corps: '');

Future<ApercuNotification?> apercuDuPush({
  required String roomId,
  required String eventId,
  @visibleForTesting Future<Client> Function() ouvrir = _ouvrirClientDuPush,
}) {
  // Ceinture de sécurité : quoi qu'il arrive, cet isolate lâche la base au
  // bout de quinze secondes. Le garde d'appel doit déjà l'empêcher d'ouvrir
  // une base tenue par l'application, mais si jamais il échouait, une attente
  // sans fin sur un verrou SQLite immobiliserait les deux côtés. Mieux vaut
  // une notification sans contenu qu'une application figée.
  return _apercuDuPush(roomId: roomId, eventId: eventId, ouvrir: ouvrir)
      .timeout(const Duration(seconds: 15), onTimeout: () => null);
}

Future<Client> _ouvrirClientDuPush() async {
  final client = await clientEphemere();
  try {
    // Le strict nécessaire : ni premier `/sync` attendu, ni chargement
    // complet des rooms. On ne veut qu'une chose, et l'utilisateur attend sa
    // notification maintenant.
    await client.init(
      waitForFirstSync: false,
      waitUntilLoadCompletedLoaded: false,
    );
  } catch (_) {
    // Jamais rendu, il ne serait refermé par personne.
    await client.dispose();
    rethrow;
  }
  return client;
}

/// Le client des push en cours, partagé : un seul à la fois sur la base.
///
/// Les push arrivent en rafale (un agent écrit trois messages, ou plusieurs
/// salons parlent à la fois), et firebase_messaging lance d'un coup ceux qui
/// ont attendu le démarrage de l'isolate. Chacun ouvrait son propre client,
/// or sqflite rend la MÊME base pour le même fichier : le premier à finir la
/// refermait sous les autres (« This database has already been closed »), qui
/// tombaient sur l'avis neutre, à la place de la notification complète déjà
/// affichée pour le salon. Du 14 au 21 décembre 2026, 132 des 235 clients ouverts
/// par le téléphone de John démarraient à moins de 3 s d'un autre
/// (REMPART-42).
Future<Client>? _clientPartage;
var _pushEnCours = 0;

/// La fermeture du client précédent : un nouveau client attend qu'elle soit
/// finie, sans quoi sqflite lui rendrait la base en train de se refermer.
Future<void> _fermeture = Future.value();

Future<ApercuNotification?> _apercuDuPush({
  required String roomId,
  required String eventId,
  required Future<Client> Function() ouvrir,
}) async {
  _pushEnCours++;
  try {
    final client = await (_clientPartage ??= _fermeture.then((_) => ouvrir()));
    // Déconnecté hors ligne, l'appareil reste inscrit sur le serveur, qui
    // continue de le réveiller : rien à annoncer. Une ouverture ratée, elle,
    // lève et garde l'avis neutre.
    if (!client.isLogged()) return dejaLu;

    final evenement = await client.getEventByPushNotification(
      PushNotification(roomId: RoomId(roomId), eventId: EventId(eventId)),
      // Ne rien écrire depuis cet isolate : l'application au premier plan peut
      // tenir la même base, et une écriture concurrente est le seul moyen
      // d'abîmer quelque chose ici. La synchronisation normale rattrapera.
      storeInDatabase: false,
    );
    // null = message déjà lu sur un autre appareil (introuvable, le SDK
    // lève) : on ne notifie pas. L'avis neutre faisait sonner le téléphone
    // pour chaque réponse d'agent lue sur la version web.
    if (evenement == null) return dejaLu;

    // Une réaction n'est pas un message, mais elle mérite d'être annoncée : on
    // répond à un agent par un ✅, et savoir qu'il a été vu compte.
    final symbole = evenement.symboleReaction;
    if (symbole != null) {
      // Ne notifier que les réactions à SES PROPRES messages : dans un groupe,
      // annoncer toutes celles qui s'échangent entre les autres ferait un
      // vacarme dont personne ne veut. En cas de doute (cible introuvable,
      // réseau absent), on se tait plutôt que de déranger pour rien.
      final cible = evenement.cibleReaction;
      if (cible == null) return dejaLu;
      Event? vise;
      try {
        vise = await evenement.room.getEventById(EventId(cible));
      } catch (e) {
        debugPrint('Push: message visé introuvable ($e)');
      }
      if (vise == null || vise.senderId != client.userID) return dejaLu;
      return composerApercu(
        texte: 'a réagi $symbole à votre message',
        nomExpediteur: await nomDeLExpediteurPourNotification(evenement),
        nomRoom: evenement.room.name.isEmpty ? null : evenement.room.name,
      );
    }

    // Une invitation : l'isolate ne connaît pas « Mes bots », il annonce donc
    // toute invitation comme une demande. Celle d'un connu sera acceptée dès
    // que l'application tournera, sans rien coûter de plus qu'un avis.
    if (evenement.type == EventTypes.RoomMember &&
        evenement.content['membership'] == 'invite' &&
        evenement.stateKey == client.userID) {
      return apercuDemande(
        nomInviteur: await nomDeLExpediteurPourNotification(evenement),
        nomGroupe: evenement.room.name.isEmpty ? null : evenement.room.name,
      );
    }

    if (evenement.type != EventTypes.Message) return null;
    // Le déchiffrement a échoué : afficher « Message chiffré » serait pire que
    // « Nouveau message », qui au moins ne parle pas d'un échec.
    if (evenement.messageType == MessageTypes.BadEncrypted) return null;

    // `texteApercu` et non le corps brut : le corps d'une pièce jointe est son
    // nom de fichier, et la notification annonçait « vocal_1788… .m4a ». Il
    // masque aussi les secrets, ce qu'une notification doit faire plus encore
    // qu'un écran déverrouillé.
    final texte = evenement.texteApercu.trim();
    if (texte.isEmpty) return null;

    // Un vocal porte son son : Android Auto le fait entendre au lieu de lire
    // « Message vocal » (voir `vocal_notification.dart`).
    return composerApercu(
      texte: texte,
      nomExpediteur: await nomDeLExpediteurPourNotification(evenement),
      nomRoom: evenement.room.name.isEmpty ? null : evenement.room.name,
    ).avecAudio(await vocalPourNotification(evenement));
  } catch (e) {
    // Base verrouillée, serveur absent, clés manquantes : rien de tout cela ne
    // doit empêcher la notification neutre de partir.
    debugPrint('Push: contenu indisponible ($e)');
    return null;
  } finally {
    if (--_pushEnCours == 0) {
      final partage = _clientPartage;
      _clientPartage = null;
      _fermeture = () async {
        try {
          await (await partage)?.dispose();
        } catch (_) {
          // Client jamais ouvert : rien à refermer.
        }
      }();
    }
  }
}
