/// Hors navigateur, le remplissage passe par le service du système, que
/// Flutter relaie lui-même.
void Function() ecouterRemplissageExterne({
  void Function(String valeur)? surIdentifiant,
  void Function(String valeur)? surMotDePasse,
  void Function(String valeur)? surNouveauMotDePasse,
}) =>
    () {};
