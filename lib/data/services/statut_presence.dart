import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:shared_preferences/shared_preferences.dart';

import 'preferences_compte.dart';

/// Le statut que l'utilisateur montre aux autres.
enum StatutChoisi {
  /// En ligne quand Rempart est à l'écran, absent sinon.
  automatique('Automatique', 'En ligne quand Rempart est ouvert'),
  absent('Absent', 'Toujours affiché absent'),
  invisible('Invisible', 'Vous apparaissez hors ligne');

  const StatutChoisi(this.libelle, this.description);

  final String libelle;
  final String description;
}

/// La présence à annoncer au serveur, selon le choix et l'état de l'app.
///
/// Rempart ne disait jamais qu'il passait en arrière-plan : chaque
/// synchronisation, même application quittée, marquait l'utilisateur « en
/// ligne », et Android garde l'application vivante longtemps. On voyait donc
/// quelqu'un « en ligne » alors qu'il n'avait plus Rempart sous les yeux.
matrix.PresenceType presenceAnnoncee(
  StatutChoisi choix, {
  required bool premierPlan,
}) =>
    switch (choix) {
      StatutChoisi.automatique => premierPlan
          ? matrix.PresenceType.online
          : matrix.PresenceType.unavailable,
      StatutChoisi.absent => matrix.PresenceType.unavailable,
      StatutChoisi.invisible => matrix.PresenceType.offline,
    };

/// Rempart est-il à l'écran ? Faux en arrière-plan, écran verrouillé compris.
///
/// `inactive` compte comme à l'écran : c'est l'état fugace du volet des
/// notifications tiré ou du sélecteur d'applications, et la présence ne doit
/// pas clignoter à chaque fois. Avant le premier état connu (démarrage),
/// l'application est en train de s'ouvrir.
bool get auPremierPlan => switch (WidgetsBinding.instance.lifecycleState) {
      null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
      _ => false,
    };

/// Tient la présence du compte à jour : au changement de statut, et à chaque
/// passage entre premier et arrière-plan.
class StatutPresence {
  StatutPresence._();

  @visibleForTesting
  factory StatutPresence.pourEssai() => StatutPresence._();

  static final instance = StatutPresence._();

  /// Le temps de laisser passer une rafale de changements d'état : quitter
  /// Rempart en traverse trois (`inactive`, `hidden`, `paused`), et en
  /// revenir autant, sans compter le volet des notifications tiré.
  static const regroupement = Duration(seconds: 2);

  /// Synapse n'accepte qu'une présence toutes les 10 secondes par compte
  /// (`rc_presence`, une rafale de 1), et répond 429 au-delà. Du 14 au 21
  /// décembre 2026, 425 des 782 envois du téléphone de John ont été refusés
  /// (REMPART-59).
  static const intervalle = Duration(seconds: 10);

  final choix = ValueNotifier(StatutChoisi.automatique);
  matrix.Client? _client;
  AppLifecycleListener? _ecoute;

  /// La dernière présence envoyée au serveur, pour ne pas la renvoyer telle
  /// quelle. Sur le web, chaque focus gagné ou perdu par la fenêtre change
  /// l'état de l'application (`resumed` / `inactive`) sans changer la
  /// présence : les envois identiques s'enchaînaient jusqu'au refus du
  /// serveur (429, relevé le 2026-11-24). Sur téléphone, même chose à chaque
  /// volet des notifications tiré.
  matrix.PresenceType? _envoyee;

  /// Laisse passer la rafale avant d'envoyer.
  Timer? _minuterie;

  /// Pas d'envoi tant qu'elle court : 10 s après le précédent, ou le délai
  /// annoncé par un refus du serveur. [_enAttente] dit qu'un envoi l'attend.
  Timer? _verrou;
  bool _enAttente = false;

  /// Relit le choix enregistré. Appelé au démarrage, avant la première
  /// synchronisation.
  Future<void> charger() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final nom = prefs.getString(cleStatutPresence);
      choix.value = StatutChoisi.values.firstWhere(
        (s) => s.name == nom,
        orElse: () => StatutChoisi.automatique,
      );
    } catch (_) {
      // Sans préférences lisibles, le comportement par défaut.
    }
  }

  /// Branche un client connecté.
  void brancher(matrix.Client client) {
    _client = client;
    _envoyee = null;
    _ecoute ??= AppLifecycleListener(onStateChange: (_) => _appliquer());
    _appliquer();
  }

  @visibleForTesting
  void arreter() {
    _ecoute?.dispose();
    _ecoute = null;
    _minuterie?.cancel();
    _verrou?.cancel();
  }

  /// Le statut suit le compte : choisi « Invisible » sur le téléphone, il
  /// l'est aussi dans le navigateur ([PreferencesCompte]).
  Future<void> choisir(StatutChoisi nouveau) async {
    choix.value = nouveau;
    _appliquer();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(cleStatutPresence, nouveau.name);
    } catch (_) {
      // Sans persistance, le choix vaut pour la session.
      return;
    }
    await PreferencesCompte.instance.modifie(cleStatutPresence);
  }

  /// Reprend le statut qu'un autre appareil vient de choisir.
  Future<void> recharger() async {
    await charger();
    _appliquer();
  }

  void _appliquer() {
    final client = _client;
    if (client == null || !client.isLogged()) return;
    // `syncPresence` accompagne chaque synchronisation : sans lui, le SDK
    // n'annonce rien, et le serveur prend toute synchronisation pour une
    // présence en ligne. Il suit sans attendre ; c'est l'envoi qui attend.
    client.syncPresence = _presence();
    _planifier();
  }

  matrix.PresenceType _presence() =>
      presenceAnnoncee(choix.value, premierPlan: auPremierPlan);

  /// Un seul envoi pour une rafale, jamais pendant [_verrou] : la présence
  /// envoyée est celle du moment, relue à l'échéance.
  void _planifier() {
    _minuterie?.cancel();
    _minuterie = Timer(regroupement, () {
      if (_verrou != null) {
        _enAttente = true;
      } else {
        unawaited(_envoyer());
      }
    });
  }

  void _verrouiller(Duration duree) {
    _verrou?.cancel();
    _verrou = Timer(duree, () {
      _verrou = null;
      if (!_enAttente) return;
      _enAttente = false;
      unawaited(_envoyer());
    });
  }

  Future<void> _envoyer() async {
    final client = _client;
    if (client == null || !client.isLogged()) return;
    final presence = _presence();
    // Revenu à la présence déjà envoyée : rien à dire au serveur.
    if (presence == _envoyee) return;
    _envoyee = presence;
    _verrouiller(intervalle);
    try {
      await client.setPresence(client.userID!, presence);
    } catch (e) {
      if (_envoyee == presence) _envoyee = null;
      final attente = e is matrix.MatrixException ? e.retryAfterMs : null;
      if (attente != null) {
        // Refusée : renvoyée après le délai que le serveur annonce.
        _verrouiller(Duration(milliseconds: attente));
        _enAttente = true;
      }
      // Sinon (réseau), le prochain changement d'état la renverra.
      debugPrint('StatutPresence : présence non envoyée ($e)');
    }
  }
}
