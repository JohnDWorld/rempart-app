import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';

import '../../core/plateforme.dart';
import '../../core/utils/nom_utilisateur.dart';
import 'appairage_service.dart';

/// Les liens qui ouvrent Rempart : un contact
/// (`https://app.rempart-messenger.fr/contact/<nom>`) ou le code de connexion
/// d'un autre appareil (`/connecter/`, lu par l'appareil photo), qui n'ouvre
/// que le scanner : son contenu est jeté.
///
/// Sur Android, le lien d'application vérifié les remet à l'application
/// installée ; dans le navigateur, c'est l'adresse même de la page. Le nom
/// attend dans [enAttente] que l'accueil l'ouvre, comme un partage : le lien
/// a pu lancer Rempart avant toute connexion. iOS n'est pas fait (il faut les
/// liens universels, donc le Mac) : le lien y ouvre la version web.
class LienContactEntrant {
  LienContactEntrant._();

  static final instance = LienContactEntrant._();

  final enAttente = ValueNotifier<String?>(null);

  /// Un lien de connexion est arrivé : l'accueil ouvre le scanner. Le lien
  /// lui-même n'est pas gardé.
  final connexionEnAttente = ValueNotifier<bool>(false);

  /// L'identifiant d'un bot dont le lien est arrivé (vide si le lien est
  /// abîmé), à proposer dès qu'une session est sûre.
  final botEnAttente = ValueNotifier<String?>(null);

  String? _dernier;
  DateTime? _recuA;

  Future<void> init() async {
    if (estWeb) {
      _recevoir(Uri.base.toString());
      return;
    }
    if (!estAndroid) return;
    // Supabase écoute déjà ce flux (`AppLinks` est partagé) : le lien qui a
    // lancé l'application y est passé avant nous, d'où `getInitialLink`.
    final liens = AppLinks();
    ecouter(liens);
    try {
      final lancement = await liens.getInitialLinkString();
      if (lancement != null) _recevoir(lancement);
    } catch (e) {
      debugPrint('Lien de contact : lancement illisible ($e)');
    }
  }

  @visibleForTesting
  void ecouter(AppLinks liens) {
    // Le même flux que Supabase, et pas `stringLinkStream` : chaque flux
    // d'`AppLinks` ouvre son abonnement au canal natif, et le second prend la
    // place du premier. « Mot de passe oublié » n'arrivait plus (REMPART-124).
    liens.uriLinkStream.listen(
      (lien) => _recevoir(lien.toString()),
      onError: (Object e) => debugPrint('Lien de contact : $e'),
    );
  }

  void _recevoir(String lien) {
    // Approuver se fait depuis un téléphone, pas depuis la version web.
    final connexion = !estWeb && AppairageService.estLienDeConnexion(lien);
    final cle = connexion ? 'connexion' : lien;
    final maintenant = DateTime.now();
    // ponytail: le lien de lancement peut arriver par les deux chemins à la
    // fois ; le même lien à moins de deux secondes est un doublon. Un vrai
    // jeton de lancement s'imposerait si l'on voyait deux fiches d'affilée.
    final recuA = _recuA;
    if (cle == _dernier &&
        recuA != null &&
        maintenant.difference(recuA) < const Duration(seconds: 2)) {
      return;
    }
    _dernier = cle;
    _recuA = maintenant;
    if (connexion) {
      connexionEnAttente.value = true;
      return;
    }
    final nom = nomDepuisLienContact(lien);
    if (nom != null) enAttente.value = nom;
    final bot = botDepuisLien(lien);
    if (bot != null) botEnAttente.value = bot;
  }

  String? prendreBot() {
    final bot = botEnAttente.value;
    botEnAttente.value = null;
    return bot;
  }

  /// Vrai si un lien de connexion attendait.
  bool prendreConnexion() {
    final attendait = connexionEnAttente.value;
    connexionEnAttente.value = false;
    return attendait;
  }

  /// Retire le nom en attente et le rend.
  String? prendre() {
    final nom = enAttente.value;
    enAttente.value = null;
    return nom;
  }
}
