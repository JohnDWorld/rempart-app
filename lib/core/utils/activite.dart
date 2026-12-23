import 'package:matrix/matrix.dart';

import 'avatar_anime.dart';

/// Ce qu'un contact fait dans une conversation, en ce moment.
///
/// Matrix sait dire « écrit » (`m.typing`), pas « enregistre un vocal ». Ce
/// second état passe donc par un signal à nous, envoyé directement aux
/// appareils des membres (message d'appareil à appareil, non chiffré : le
/// serveur voit « Léa enregistre dans ce salon », comme il voit déjà « Léa
/// écrit »). Les autres clients Matrix l'ignorent.
const typeSignalEnregistrement = 'fr.rempart.enregistrement';

/// L'émetteur répète le signal à cet intervalle tant qu'il enregistre.
const repetitionSignalEnregistrement = Duration(seconds: 15);

/// Sans nouvelles depuis ce délai, l'indicateur s'éteint : une application
/// qui plante en plein enregistrement ne doit pas le laisser allumé.
const vieSignalEnregistrement = Duration(seconds: 30);

Map<String, Object> contenuSignalEnregistrement(
  String roomId, {
  required bool actif,
  required DateTime maintenant,
}) =>
    {
      'room_id': roomId,
      'actif': actif,
      'ts': maintenant.millisecondsSinceEpoch,
    };

/// L'état que porte [evenement] pour [roomId], ou `null` s'il ne compte pas.
///
/// Un signal ancien est écarté : le SDK garde en file un envoi échoué et le
/// rejoue plus tard, et un téléphone resté hors ligne reçoit d'un bloc ce qui
/// l'attendait. Sans l'heure, l'un ou l'autre ferait « enregistrer » un
/// contact qui a fini depuis longtemps.
bool? etatSignalEnregistrement(
  ToDeviceEvent evenement, {
  required String roomId,
  required String? moi,
  required DateTime maintenant,
}) {
  if (evenement.type != typeSignalEnregistrement) return null;
  if (evenement.sender == moi) return null;
  final contenu = evenement.content;
  if (contenu['room_id'] != roomId) return null;
  final actif = contenu['actif'];
  final ts = contenu['ts'];
  if (actif is! bool || ts is! int) return null;
  final age = maintenant.difference(DateTime.fromMillisecondsSinceEpoch(ts));
  if (age > vieSignalEnregistrement) return null;
  return actif;
}

/// Ce que dit faire un agent : le greffon activite-rempart des agents du
/// village, ou `/v1/sendActivity` de la passerelle pour un bot de l'API.
/// Même voie que l'enregistrement (d'appareil à appareil, non chiffré), même
/// répétition toutes les 15 s, contenu `{room_id, etat, libelle, ts}`.
const typeSignalActivite = 'fr.rempart.activite';

/// Sans nouvelles depuis ce délai, l'agent ne fait plus rien qu'on sache.
const vieSignalActivite = Duration(seconds: 30);

/// Ce que l'agent fait : ses états sont les boucles de son avatar (« repos »
/// éteint le signal), et [libelle] le précise (« 🔎 Cherche sur le web »),
/// vide s'il n'en dit pas plus.
typedef ActiviteAgent = ({BoucleAvatar etat, String libelle, DateTime ts});

/// L'activité que porte [evenement] pour [roomId], ou `null` si elle ne compte
/// pas (autre salon, de moi, état inconnu, trop ancienne : voir
/// [etatSignalEnregistrement]).
ActiviteAgent? lireSignalActivite(
  ToDeviceEvent evenement, {
  required String roomId,
  required String? moi,
  required DateTime maintenant,
}) {
  if (evenement.type != typeSignalActivite) return null;
  if (evenement.sender == moi) return null;
  final contenu = evenement.content;
  if (contenu['room_id'] != roomId) return null;
  final etat = BoucleAvatar.values.asNameMap()[contenu['etat']];
  final ts = contenu['ts'];
  if (etat == null || ts is! int) return null;
  final quand = DateTime.fromMillisecondsSinceEpoch(ts);
  if (maintenant.difference(quand) > vieSignalActivite) return null;
  final libelle = contenu['libelle'];
  return (
    etat: etat,
    libelle: libelle is String ? libelle.trim() : '',
    ts: quand,
  );
}

/// Les agents d'un salon qui disent faire quelque chose, un par expéditeur.
///
/// Le signal le plus récent l'emporte : un signal rejoué plus vieux que le
/// dernier vu (le SDK rejoue ses envois échoués) ne ranime pas un agent qui a
/// fini, et « repos » l'éteint.
class ActivitesDuSalon {
  final _vivantes = <String, ActiviteAgent>{};
  final _derniers = <String, DateTime>{};

  Map<String, ActiviteAgent> get vivantes => Map.unmodifiable(_vivantes);

  /// Prend le signal [activite] de [expediteur] ; vrai si l'affichage change.
  bool recevoir(String expediteur, ActiviteAgent activite) {
    final dernier = _derniers[expediteur];
    if (dernier != null && !activite.ts.isAfter(dernier)) return false;
    _derniers[expediteur] = activite.ts;
    if (activite.etat == BoucleAvatar.repos) {
      return _vivantes.remove(expediteur) != null;
    }
    _vivantes[expediteur] = activite;
    return true;
  }

  /// [expediteur] n'a plus donné de nouvelles : vrai s'il était affiché.
  bool eteindre(String expediteur) => _vivantes.remove(expediteur) != null;
}

/// Ce que l'en-tête dit de l'agent : son libellé, sinon son état.
String libelleActiviteAgent(ActiviteAgent activite) {
  if (activite.libelle.isNotEmpty) return activite.libelle;
  return switch (activite.etat) {
    BoucleAvatar.reflechit => 'Réfléchit…',
    BoucleAvatar.travaille => 'Travaille…',
    BoucleAvatar.parle || BoucleAvatar.repos => 'Écrit…',
  };
}

/// Sous-titre d'un groupe où des agents disent ce qu'ils font : chacun par son
/// nom (« Kvasir : 🔎 Cherche sur le web »), puis les [autres] qui écrivent.
/// Un agent qui signale son activité écrit aussi : l'appelant l'écarte des
/// [autres], sans quoi il serait nommé deux fois.
String libelleActiviteGroupe({
  required List<({String nom, ActiviteAgent activite})> agents,
  required List<String> autres,
}) =>
    [
      for (final a in agents) '${a.nom} : ${libelleActiviteAgent(a.activite)}',
      if (autres.isNotEmpty)
        libelleActivite(direct: false, noms: autres, enregistre: false),
    ].join(' · ');

/// Sous-titre de l'en-tête pendant qu'un ou plusieurs membres écrivent, ou
/// enregistrent un vocal.
///
/// En tête-à-tête, nommer l'autre redirait l'en-tête ; dans un groupe, le nom
/// est justement l'information utile.
String libelleActivite({
  required bool direct,
  required List<String> noms,
  required bool enregistre,
}) {
  if (direct) {
    return enregistre ? 'enregistre un vocal...' : "en train d'écrire...";
  }
  if (noms.length == 1) {
    return enregistre
        ? '${noms.first} enregistre un vocal...'
        : '${noms.first} écrit...';
  }
  if (noms.length == 2) {
    return enregistre
        ? '${noms[0]} et ${noms[1]} enregistrent un vocal...'
        : '${noms[0]} et ${noms[1]} écrivent...';
  }
  return enregistre
      ? 'plusieurs personnes enregistrent un vocal...'
      : 'plusieurs personnes écrivent...';
}
