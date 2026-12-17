/// Les avatars animés des bots : le kit d'images d'un agent, et la boucle à
/// jouer selon ce qu'il fait.
///
/// Le kit vit dans le profil Matrix du bot, champ [cleKitAvatar] (champs de
/// profil personnalisés, MSC4133, stables depuis Matrix 1.16) : un objet qui
/// associe chaque expression à son média, posé par l'Atelier avec le jeton du
/// bot. Tout client peut le lire ; ceux qui l'ignorent gardent l'avatar fixe.
library;

/// Le champ de profil qui porte le kit.
const cleKitAvatar = 'fr.rempart.avatar_kit';

/// Les expressions du kit (noms des fichiers de l'Atelier, sans accent).
const expressionsKit = {
  'neutre',
  'sourire',
  'parle',
  'reflechit',
  'surpris',
  'concentre',
  'travail',
};

/// Les boucles vidéo du kit, des WebP animés (figurines 3D de l'Atelier) :
/// quand elles existent, elles remplacent l'animation montée à partir des
/// images fixes. Un WebP animé et non une vidéo : Flutter le lit comme une
/// image sur Android, iOS et le web, sans lecteur, quand iOS ne lit pas le
/// webm. Format attendu : carré de 384 px, cadrage et fond de « neutre ».
const bouclesVideoKit = {
  BoucleAvatar.repos: 'boucle_repos',
  BoucleAvatar.reflechit: 'boucle_reflechit',
  BoucleAvatar.travaille: 'boucle_travail',
};

/// Le kit lu dans le profil : expression (ou boucle vidéo) vers média
/// `mxc://`, ou `null` s'il n'y en a pas d'utilisable. Le champ vient d'un
/// tiers : une clé inconnue ou une valeur qui n'est pas un média Matrix est
/// écartée, et sans « neutre », rien sur quoi retomber, donc pas de kit.
Map<String, Uri>? lireKitAvatar(Object? valeur) {
  if (valeur is! Map) return null;
  final kit = <String, Uri>{};
  for (final MapEntry(:key, :value) in valeur.entries) {
    final connue =
        expressionsKit.contains(key) || bouclesVideoKit.containsValue(key);
    if (!connue || value is! String) continue;
    final uri = Uri.tryParse(value);
    if (uri == null || uri.scheme != 'mxc' || uri.host.isEmpty) continue;
    kit[key as String] = uri;
  }
  return kit.containsKey('neutre') ? kit : null;
}

/// Les quatre boucles d'un avatar.
enum BoucleAvatar {
  /// Respiration lente, sur l'image « neutre ».
  repos,

  /// Le regard qui monte et de petits points, sur l'image « reflechit ».
  reflechit,

  /// L'image « travail » qui s'agite, comme on tape au clavier.
  travaille,

  /// Fondu continu entre « neutre » et « parle ».
  parle,
}

/// Au-delà, un bot qui écrit est en train d'exécuter une demande : un agent
/// signale qu'il écrit pendant TOUT son travail (outils, recherches), pas
/// seulement pendant la rédaction.
const dureeReflexion = Duration(seconds: 5);

/// Le temps de « dire » une réponse qui vient d'arriver.
const dureeParole = Duration(seconds: 3);

/// Sans réponse ni saisie au bout d'une minute, il ne réfléchit plus : il ne
/// répondra sans doute pas (agent arrêté).
const attenteMax = Duration(minutes: 1);

/// La boucle à jouer, et dans combien de temps reposer la question (`null` :
/// rien ne changera sans nouvel événement).
///
/// [ecritDepuis] : depuis quand le bot signale qu'il écrit (`null` s'il
/// n'écrit pas). [dernierMessage] : quand le dernier message de la
/// conversation a été vu, [dernierEstDeLui] disant s'il vient du bot.
({BoucleAvatar boucle, Duration? revoir}) boucleAvatar({
  required DateTime maintenant,
  DateTime? ecritDepuis,
  DateTime? dernierMessage,
  bool dernierEstDeLui = false,
}) {
  if (ecritDepuis != null) {
    final reste = dureeReflexion - maintenant.difference(ecritDepuis);
    return reste > Duration.zero
        ? (boucle: BoucleAvatar.reflechit, revoir: reste)
        : (boucle: BoucleAvatar.travaille, revoir: null);
  }
  if (dernierMessage != null) {
    final age = maintenant.difference(dernierMessage);
    final reste = (dernierEstDeLui ? dureeParole : attenteMax) - age;
    if (reste > Duration.zero) {
      return (
        boucle: dernierEstDeLui ? BoucleAvatar.parle : BoucleAvatar.reflechit,
        revoir: reste,
      );
    }
  }
  return (boucle: BoucleAvatar.repos, revoir: null);
}
