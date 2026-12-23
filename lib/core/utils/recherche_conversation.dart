import 'package:intl/intl.dart';

/// Où en est la lecture de l'historique pendant une recherche.
///
/// La conversation n'a en mémoire que ses derniers messages : tant qu'il reste
/// de l'historique à lire, « aucun message » serait faux. D'où ces trois états,
/// que la recherche affiche au lieu de conclure trop tôt.
enum EtatRecherche {
  /// Des messages plus anciens sont en train d'être lus.
  enCours,

  /// Lecture interrompue avant le début de la conversation : bouton
  /// « Arrêter », ou erreur réseau. Ce qui n'a pas été lu reste à lire.
  arretee,

  /// Toute la conversation a été lue : « aucun » veut enfin dire aucun.
  complete,
}

/// Le jour d'un message, tel qu'on l'écrit à l'utilisateur.
String _jour(DateTime date) => DateFormat('d MMM y', 'fr_FR').format(date);

/// Les messages lus mais restés chiffrés, faute de clé : ils n'ont pas été
/// cherchés, et le taire ferait mentir « toute la conversation ».
String _illisibles(int n) =>
    n > 1 ? '$n messages illisibles' : '$n message illisible';

/// Bandeau de la recherche : ce qui est trouvé, et jusqu'où on a lu.
///
/// [plusAncien] est la date du plus ancien message lu, `null` tant qu'aucun
/// n'est chargé.
String texteRecherche({
  required String recherche,
  required int resultats,
  required EtatRecherche etat,
  DateTime? plusAncien,
  int illisibles = 0,
}) {
  if (recherche.trim().isEmpty) {
    return 'Tapez pour rechercher dans cette conversation';
  }
  final pluriel = resultats > 1 ? 's' : '';
  var trouves = '$resultats message$pluriel trouvé$pluriel';
  if (illisibles > 0) trouves = '$trouves · ${_illisibles(illisibles)}';
  if (etat == EtatRecherche.complete) {
    return illisibles > 0 ? trouves : '$trouves · toute la conversation';
  }
  if (plusAncien == null) {
    return etat == EtatRecherche.enCours
        ? "$trouves · lecture de l'historique..."
        : trouves;
  }
  final suite = etat == EtatRecherche.enCours ? '...' : '';
  return "$trouves · lu jusqu'au ${_jour(plusAncien)}$suite";
}

/// Titre de l'écran sans résultat.
String titreAucunResultat(EtatRecherche etat) => etat == EtatRecherche.enCours
    ? 'Recherche en cours...'
    : 'Aucun message trouvé';

/// Sous-titre de l'écran sans résultat.
///
/// Il ne dit « aucun » qu'une fois toute la conversation lue ; avant, il dit
/// où en est la lecture, pour qu'un message plus ancien ne passe pas pour
/// inexistant.
String detailAucunResultat({
  required String recherche,
  required EtatRecherche etat,
  DateTime? plusAncien,
  int illisibles = 0,
}) {
  switch (etat) {
    case EtatRecherche.enCours:
      return plusAncien == null
          ? 'Lecture des messages plus anciens...'
          : "Lecture des messages d'avant le ${_jour(plusAncien)}...";
    case EtatRecherche.arretee:
      return plusAncien == null
          ? 'Reprenez la recherche pour lire les messages plus anciens'
          : 'Rien dans les messages depuis le ${_jour(plusAncien)} · '
                'reprenez la recherche pour remonter plus loin';
    case EtatRecherche.complete:
      return illisibles > 0
          ? 'Aucun message lisible ne contient « $recherche » · '
                '${_illisibles(illisibles)} sur cet appareil'
          : 'Aucun message ne contient « $recherche »';
  }
}
