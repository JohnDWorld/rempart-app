import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Relaie ce qu'un gestionnaire de mots de passe en extension (Proton Pass,
/// Bitwarden...) écrit dans les champs de connexion et de mot de passe.
///
/// Flutter web (3.50) ne l'entend pas : le menu de l'extension prend le focus,
/// le moteur ferme alors la saisie et cesse d'écouter les champs, et la valeur
/// écrite juste après se perd (flutter/flutter#174773, correctif en attente
/// dans la PR #190126). La taille des champs, elle, est rendue par la règle de
/// `web/index.html`. Seuls les événements fabriqués par une page ou une
/// extension (`isTrusted` faux) sont relayés : la frappe reste au moteur, et
/// réécrire le texte à chaque touche déplacerait le curseur.
/// Rend de quoi arrêter l'écoute.
void Function() ecouterRemplissageExterne({
  void Function(String valeur)? surIdentifiant,
  void Function(String valeur)? surMotDePasse,
  void Function(String valeur)? surNouveauMotDePasse,
}) {
  var actif = true;
  final relais = ((web.Event e) {
    final cible = e.target;
    if (!actif || e.isTrusted || !_estUnChamp(cible)) return;
    final champ = cible! as web.HTMLInputElement;
    switch (champ.autocomplete) {
      case 'username' || 'email':
        surIdentifiant?.call(champ.value);
      case 'current-password':
        surMotDePasse?.call(champ.value);
      case 'new-password':
        surNouveauMotDePasse?.call(champ.value);
    }
  }).toJS;
  // Quand l'extension rend le focus au champ qu'on vient de quitter, Flutter
  // le remplace aussitôt par un neuf : l'ancien sort de la page AVANT d'être
  // rempli, et un écouteur du document ne l'entend plus. On s'abonne donc au
  // champ lui-même à chaque focus (le navigateur ignore un abonnement en
  // double), en plus du document.
  final abonner = ((web.Event e) {
    final cible = e.target;
    if (_estUnChamp(cible)) cible!.addEventListener('input', relais);
  }).toJS;
  web.document
    ..addEventListener('input', relais, true.toJS)
    ..addEventListener('focusin', abonner, true.toJS);
  return () {
    actif = false;
    web.document
      ..removeEventListener('input', relais, true.toJS)
      ..removeEventListener('focusin', abonner, true.toJS);
  };
}

bool _estUnChamp(web.EventTarget? cible) =>
    cible != null && cible.isA<web.HTMLInputElement>();
