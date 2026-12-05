import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import '../../core/plateforme.dart';

/// L'application principale est-elle vivante dans ce processus ?
///
/// Question vitale pour l'isolate d'arrière-plan : si l'application tourne
/// encore, sa base locale est **ouverte**, et y brancher un second client
/// Matrix fait se disputer le verrou SQLite. Le symptôme n'a alors plus rien à
/// voir avec sa cause : au retour dans l'application, la synchronisation part
/// en erreur, le bandeau « hors ligne » s'affiche et plus rien ne s'ouvre.
///
/// Un booléen partagé ne suffirait pas : chaque isolate a ses propres
/// variables, et le singleton de l'isolate d'arrière-plan naît toujours
/// « déconnecté ». `IsolateNameServer` est le seul registre commun aux
/// isolates d'un même processus, et il disparaît avec lui : quand Android tue
/// l'application, le nom n'est plus enregistré et l'arrière-plan retrouve le
/// droit d'ouvrir la base. C'est exactement la distinction voulue.
class PresenceIsolate {
  PresenceIsolate._();

  static const _nom = 'rempart_app_principale';

  /// Clé du port où l'application répond à [demander].
  static const _reponse = '_reponse';

  static ReceivePort? _port;

  /// À appeler au démarrage de l'application : annonce qu'elle vit ici.
  ///
  /// Sans effet sur le web, où `IsolateNameServer` n'existe pas : ses méthodes
  /// y lèvent `UnimplementedError`, ce qui faisait planter le démarrage et
  /// n'affichait qu'une page blanche. Rien à annoncer de toute façon : le web
  /// n'a ni isolate d'arrière-plan ni notifications poussées, donc personne
  /// pour ouvrir une seconde base derrière nous.
  static void annoncer() {
    if (estWeb || _port != null) return;
    // Un enregistrement précédent peut subsister après un redémarrage à chaud
    // du moteur Flutter : le nom serait alors pris, et l'annonce ignorée.
    IsolateNameServer.removePortNameMapping(_nom);
    final port = _port = ReceivePort();
    IsolateNameServer.registerPortWithName(port.sendPort, _nom);
    port.listen((message) async {
      final reponse = message is Map ? message[_reponse] : null;
      var traite = false;
      try {
        final agir = surMessage;
        if (agir != null) {
          await agir(message);
          traite = true;
        }
      } catch (_) {
        // Rendu faux à l'appelant, qui se rabat sur ce qu'il peut faire seul.
      } finally {
        if (reponse is SendPort) reponse.send(traite);
      }
    });
  }

  /// Retire l'annonce : l'application ne vit plus ici.
  static void retirer() {
    if (estWeb) return;
    IsolateNameServer.removePortNameMapping(_nom);
    _port?.close();
    _port = null;
  }

  /// Ce que l'application fait d'un message reçu par [relayer] ou
  /// [demander].
  static Future<void> Function(Object? message)? surMessage;

  /// Confie [message] à l'application principale si elle tourne dans ce
  /// processus, et rend faux sinon : l'appelant agit alors lui-même. C'est
  /// ainsi qu'un isolate d'arrière-plan fait agir le client de l'application
  /// au lieu d'en ouvrir un second sur la même base.
  static bool relayer(Object? message) {
    if (estWeb) return false;
    final port = IsolateNameServer.lookupPortByName(_nom);
    if (port == null) return false;
    port.send(message);
    return true;
  }

  /// Comme [relayer], mais attend que l'application ait FINI.
  ///
  /// Rend null si elle ne tourne pas ici (l'appelant agit alors lui-même),
  /// vrai si elle a traité [message], faux si elle a échoué ou n'a pas
  /// répondu dans [delai].
  ///
  /// Attendre est ce qui compte. Une application quittée depuis quelques
  /// minutes vit encore, mais Android a gelé son processus, et sa
  /// synchronisation est restée coupée en plein vol. Le push dégèle le
  /// processus le temps de son traitement, puis Android le regèle : rendre la
  /// main aussitôt, c'était laisser l'application sans le temps de rien
  /// recevoir. Un message sur trois, poussé dans l'heure qui suivait l'usage
  /// de Rempart, ne notifiait pas ; une journée entière le 2026-12-05.
  static Future<bool?> demander(
    Map<String, Object?> message, {
    Duration delai = const Duration(seconds: 25),
  }) async {
    if (estWeb) return null;
    final port = IsolateNameServer.lookupPortByName(_nom);
    if (port == null) return null;
    final reponse = ReceivePort();
    try {
      port.send({...message, _reponse: reponse.sendPort});
      return await reponse.first.timeout(delai) == true;
    } on TimeoutException {
      return false;
    } finally {
      reponse.close();
    }
  }

  /// Vrai si l'application principale tourne dans ce processus.
  ///
  /// Faux sur le web, faute de registre : la question ne s'y pose pas, rien
  /// ne tourne en arrière-plan.
  static bool get applicationVivante =>
      !estWeb && IsolateNameServer.lookupPortByName(_nom) != null;
}
