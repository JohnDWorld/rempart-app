/// Hors navigateur, le remplissage passe par le service du système, que
/// Flutter relaie lui-même.
void Function() ecouterRemplissageExterne({
  required void Function(String valeur) surIdentifiant,
  required void Function(String valeur) surMotDePasse,
}) =>
    () {};
