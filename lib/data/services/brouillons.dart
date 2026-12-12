import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/plateforme.dart';
import '../../core/utils/brouillon.dart';

/// Où le dossier de brouillons est gardé.
///
/// Abstrait pour que les règles (un brouillon par conversation, effacement à
/// l'envoi) s'éprouvent sans fichier ni appareil.
abstract interface class DepotBrouillons {
  /// Le dossier tel qu'il a été écrit, ou `null` s'il n'y en a pas encore.
  Future<String?> lire();

  Future<void> ecrire(String contenu);
}

/// Le nom du fichier, à côté de la base du SDK.
const _nomFichier = 'brouillons.json';

/// Un fichier du dossier **Documents** de l'application, celui-là même qui
/// porte la base Matrix.
///
/// Un brouillon est du texte en clair : il demande la protection des autres
/// données locales, pas moins. Ce dossier l'a déjà : Android le garde hors de
/// ses sauvegardes (`allowBackup="false"` et `dataExtractionRules`, nuage
/// comme transfert d'appareil) et iOS l'exclut à chaque lancement
/// (`AppDelegate.exclureDocumentsDesSauvegardes`). Les préférences, elles, ne
/// conviennent pas : sur iPhone, `NSUserDefaults` part dans iCloud, et le
/// message commencé sortirait de l'appareil.
class DepotFichier implements DepotBrouillons {
  @override
  Future<String?> lire() async {
    final fichier = await _fichier();
    if (!fichier.existsSync()) return null;
    return fichier.readAsString();
  }

  @override
  Future<void> ecrire(String contenu) async {
    final fichier = await _fichier();
    // Écrire à côté puis renommer : `writeAsString` tronque d'abord, et une
    // coupure en pleine écriture laisserait un fichier à moitié écrit, donc
    // illisible, donc TOUS les brouillons perdus et pas seulement le dernier.
    final provisoire = File('${fichier.path}.tmp');
    await provisoire.writeAsString(contenu, flush: true);
    await provisoire.rename(fichier.path);
  }

  Future<File> _fichier() async {
    final dossier = await getApplicationDocumentsDirectory();
    return File('${dossier.path}/$_nomFichier');
  }
}

/// La mémoire seule, pour le web.
///
/// Limite assumée : dans un navigateur, le brouillon ne survit pas au
/// rechargement de la page. Rien de sensible n'est écrit côté navigateur (même
/// règle que le mot de passe Matrix, relu de Supabase à chaque session), et un
/// message commencé posé dans le stockage local y resterait en clair, sur une
/// machine souvent partagée.
class DepotMemoire implements DepotBrouillons {
  String? _contenu;

  @override
  Future<String?> lire() async => _contenu;

  @override
  Future<void> ecrire(String contenu) async => _contenu = contenu;
}

/// Attente avant d'écrire sur le disque.
///
/// Assez court pour qu'une application tuée juste après la frappe garde le
/// texte, assez long pour ne pas écrire le fichier à chaque lettre.
const _delaiEcriture = Duration(milliseconds: 600);

/// Les messages commencés et non envoyés, un par conversation.
///
/// Changer de conversation effaçait le texte en cours : on ne pouvait pas
/// répondre à un message plus urgent sans perdre ce qu'on écrivait. Le
/// brouillon est gardé à la sortie de la conversation, remis au retour avec le
/// message cité, et il survit à la fermeture de l'application.
///
/// Il ne part JAMAIS au serveur : rien ici ne touche à Matrix, et le texte
/// n'est chiffré pour personne tant qu'il n'est pas envoyé.
class Brouillons {
  Brouillons(this._depot);

  /// Le dossier de l'application. Chargé par l'amorçage, derrière l'écran de
  /// démarrage, avant que la liste des conversations ne s'affiche.
  static final Brouillons instance =
      Brouillons(estWeb ? DepotMemoire() : DepotFichier());

  final DepotBrouillons _depot;

  final _brouillons = <String, Brouillon>{};

  /// Révision du dossier : la liste des conversations s'y accroche pour
  /// afficher « Brouillon : … » sans attendre autre chose.
  final _revision = ValueNotifier<int>(0);

  Timer? _ecritureDifferee;

  /// Le dossier a changé depuis la dernière écriture.
  ///
  /// Sans ce drapeau, la sortie de chaque conversation réécrirait le fichier,
  /// y compris celle qu'on vient d'ouvrir et de refermer sans rien taper.
  bool _aEcrire = false;

  /// Les écritures s'enchaînent : deux `writeAsString` concurrents sur le même
  /// fichier laisseraient le dernier arrivé décider du contenu.
  Future<void> _enCours = Future.value();

  /// Signal de changement, pour qui vit hors du graphe Riverpod.
  Listenable get changements => _revision;

  /// Tous les brouillons, par identifiant de conversation.
  Map<String, Brouillon> get tous => Map.unmodifiable(_brouillons);

  Brouillon? pour(String roomId) => _brouillons[roomId];

  /// Relit le dossier enregistré. Best-effort : sans lui, les brouillons ne
  /// valent que pour la session, ce qui vaut mieux qu'une application qui ne
  /// démarre pas.
  Future<void> charger() async {
    try {
      final contenu = await _depot.lire();
      _brouillons
        ..clear()
        ..addAll(decoderBrouillons(contenu));
      _revision.value++;
    } catch (e) {
      debugPrint('Brouillons: dossier non relu ($e)');
    }
  }

  /// Retient le brouillon d'une conversation, ou l'efface si le champ est vide.
  ///
  /// Un brouillon vide n'existe pas : vider le champ efface le brouillon, et
  /// la conversation retrouve son dernier message dans la liste.
  void definir(String roomId, Brouillon? brouillon) {
    final garder =
        brouillon == null || brouillon.estVide ? null : brouillon;
    // Rien de neuf : ni signal (la liste se redessinerait), ni écriture.
    if (_brouillons[roomId] == garder) return;
    if (garder == null) {
      _brouillons.remove(roomId);
    } else {
      _brouillons[roomId] = garder;
    }
    _revision.value++;
    _aEcrire = true;
    _differerEcriture();
  }

  /// À l'envoi du message, ou quand on vide le champ.
  void effacer(String roomId) => definir(roomId, null);

  /// Écrit sans attendre le délai : à la sortie de la conversation et au
  /// passage en arrière-plan, les deux moments où l'application peut être tuée
  /// sans que personne ne la prévienne.
  Future<void> enregistrerMaintenant() {
    _ecritureDifferee?.cancel();
    _ecritureDifferee = null;
    return _ecrire();
  }

  /// Plus aucun brouillon : à la déconnexion, le texte commencé par le compte
  /// précédent n'a rien à faire sur l'appareil.
  Future<void> vider() {
    _brouillons.clear();
    _revision.value++;
    _aEcrire = true;
    return enregistrerMaintenant();
  }

  void _differerEcriture() {
    _ecritureDifferee?.cancel();
    _ecritureDifferee = Timer(_delaiEcriture, () {
      _ecritureDifferee = null;
      unawaited(_ecrire());
    });
  }

  Future<void> _ecrire() {
    if (!_aEcrire) return _enCours;
    _aEcrire = false;
    final contenu = encoderBrouillons(_brouillons);
    // Le contenu est figé ici, avant la file : c'est l'état du dossier au
    // moment de la demande, et non celui qu'il aura quand son tour viendra.
    return _enCours = _enCours.then((_) async {
      try {
        await _depot.ecrire(contenu);
      } catch (e) {
        // Stockage plein ou en lecture seule : le brouillon vaut alors pour la
        // session. Rien à dire à l'utilisateur, qui n'y peut rien ici.
        debugPrint('Brouillons: dossier non enregistré ($e)');
      }
    });
  }
}
