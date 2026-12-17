import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/emoji_jaime.dart';
import '../providers/taille_texte.dart';
import 'statut_presence.dart';

/// Les choix qui suivent le compte d'un appareil à l'autre : un emoji
/// « j'aime » choisi sur le téléphone vaut aussi dans le navigateur.
///
/// Ils vivent dans les « account data » du compte Matrix, sur notre serveur
/// (`fr.rempart.preferences`), la voie que Matrix prévoit pour cela (Element y
/// garde ses propres réglages, le SDK y range `m.direct` et les règles de
/// push). En clair pour le serveur, comme ces deux-là : rien n'y est secret,
/// ce sont des choix d'affichage, un statut que le serveur voit déjà passer,
/// et des identifiants de salons dont il connaît déjà les membres. Les
/// chiffrer par le coffre (SSSS) les rendrait illisibles à une session
/// ouverte par code QR, qui n'a pas la phrase du coffre.
///
/// Ce qui reste propre à un appareil n'est pas ici : contenu des
/// notifications (l'écran verrouillé de CE téléphone), photos reçues vers la
/// galerie, voie de push, brouillons, tout ce qui touche aux clés.
///
/// Chaque réglage garde aussi l'heure de son dernier changement, sur
/// l'appareil comme sur le serveur : quand deux appareils divergent, le
/// changement le plus récent l'emporte (voir [fusionnerPreferences]).
class PreferencesCompte {
  PreferencesCompte._();

  static final instance = PreferencesCompte._();

  /// Type de l'événement d'account data.
  static const type = 'fr.rempart.preferences';

  /// Le compte Matrix à qui appartiennent les réglages de cet appareil. Sans
  /// lui, après une déconnexion, les archives d'un compte (des identifiants de
  /// salons) partiraient sur le compte suivant.
  static const _cleCompte = 'preferences_compte_de';

  final _changements = StreamController<Set<String>>.broadcast();

  /// Les réglages qu'un autre appareil vient de changer, déjà écrits dans les
  /// préférences de celui-ci : l'interface les relit.
  Stream<Set<String>> get changements => _changements.stream;

  matrix.Client? _client;
  StreamSubscription<matrix.SyncUpdate>? _abonnement;

  /// Le compte dont la première fusion est faite. Avant elle, un changement
  /// local attend : publier avant d'avoir lu le serveur écraserait ce qu'un
  /// autre appareil y a mis.
  String? _fusionnePour;
  bool _aRepublier = false;
  Future<void> _file = Future.value();

  /// Branche le client principal (jamais le client éphémère du push). La
  /// fusion part à la première synchronisation, puis à chaque fois qu'un
  /// autre appareil change un réglage.
  void brancher(matrix.Client client) {
    if (identical(client, _client)) return;
    unawaited(_abonnement?.cancel());
    _client = client;
    _fusionnePour = null;
    _abonnement = client.onSync.stream.listen((maj) {
      final moi = client.userID;
      if (moi == null) return;
      final recu =
          maj.accountData?.any((evenement) => evenement.type == type) ?? false;
      if (_fusionnePour != moi || recu || _aRepublier) _planifier();
    });
  }

  /// À appeler après avoir enregistré un réglage synchronisé sur cet
  /// appareil : note l'heure du changement, puis le publie.
  Future<void> modifie(String cle) async {
    assert(clesSynchronisees.contains(cle), 'Réglage non synchronisé : $cle');
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(
        _cleDate(cle),
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {
      return;
    }
    if (_fusionnePour != null && _fusionnePour == _client?.userID) {
      _planifier();
    }
  }

  void _planifier() {
    _file = _file.then((_) => _fusionner()).catchError((Object e) {
      debugPrint('PreferencesCompte : fusion interrompue ($e)');
    });
  }

  Future<void> _fusionner() async {
    final client = _client;
    final moi = client?.userID;
    if (client == null || moi == null || !client.isLogged()) return;
    final prefs = await SharedPreferences.getInstance();

    final changees = <String>{};
    final proprietaire = prefs.getString(_cleCompte);
    if (proprietaire != null && proprietaire != moi) {
      // Un autre compte s'est connecté sur cet appareil : ses réglages ne
      // passent pas sur celui-ci, ils repartent des valeurs par défaut, puis
      // de celles du nouveau compte.
      for (final cle in clesSynchronisees) {
        await prefs.remove(cle);
        await prefs.remove(_cleDate(cle));
      }
      changees.addAll(clesSynchronisees);
    }
    if (proprietaire != moi) await prefs.setString(_cleCompte, moi);

    final brut = Map<String, Object?>.of(
      client.accountData[type]?.content ?? const <String, Object?>{},
    );
    final resultat = fusionnerPreferences(
      local: _lireLocal(prefs),
      distant: lirePreferencesDistantes(brut),
    );

    for (final MapEntry(key: cle, value: choix) in resultat.aEcrire.entries) {
      final valeur = choix.valeur;
      if (valeur is List<String>) {
        await prefs.setStringList(cle, valeur);
      } else {
        await prefs.setString(cle, valeur as String);
      }
      await prefs.setInt(_cleDate(cle), choix.le);
      changees.add(cle);
    }
    if (changees.isNotEmpty) _changements.add(changees);

    _fusionnePour = moi;
    if (resultat.aPublier.isEmpty) {
      _aRepublier = false;
      return;
    }
    for (final MapEntry(key: cle, value: choix)
        in resultat.aPublier.entries) {
      brut[cle] = choix.versJson();
    }
    try {
      await client.setAccountData(moi, type, brut);
      _aRepublier = false;
    } catch (e) {
      // Hors ligne : la prochaine synchronisation réessaiera.
      _aRepublier = true;
      debugPrint('PreferencesCompte : réglages non publiés ($e)');
    }
  }

  Map<String, ChoixDate> _lireLocal(SharedPreferences prefs) {
    final local = <String, ChoixDate>{};
    for (final cle in clesSynchronisees) {
      final valeur = cle == cleArchives
          ? prefs.getStringList(cle)
          : prefs.getString(cle);
      if (valeur == null || !valeurAcceptee(cle, valeur)) continue;
      local[cle] = ChoixDate(valeur, prefs.getInt(_cleDate(cle)) ?? 0);
    }
    return local;
  }

  static String _cleDate(String cle) => '${cle}_modifie_le';
}

/// Clés des préférences locales qui suivent le compte. Ce sont les clés
/// historiques de `SharedPreferences` : les choix faits avant la
/// synchronisation sont repris tels quels.
const cleEmojiJaime = 'emoji_jaime';
const cleModeTheme = 'mode_theme';
const cleTailleTexte = 'taille_texte';
const cleStatutPresence = 'statut_presence';
const cleArchives = 'archived_rooms';

const clesSynchronisees = {
  cleEmojiJaime,
  cleModeTheme,
  cleTailleTexte,
  cleStatutPresence,
  cleArchives,
};

/// Une valeur et l'heure de son dernier changement, en millisecondes. `le`
/// vaut 0 pour un choix fait avant la synchronisation, dont on ne sait pas
/// la date.
@immutable
class ChoixDate {
  const ChoixDate(this.valeur, this.le);

  /// Un texte, ou une liste de textes pour les archives.
  final Object valeur;
  final int le;

  Map<String, Object?> versJson() => {'valeur': valeur, 'le': le};

  bool memeValeur(ChoixDate autre) {
    final a = valeur;
    final b = autre.valeur;
    if (a is List<String> && b is List<String>) {
      return setEquals(a.toSet(), b.toSet());
    }
    return a == b;
  }
}

/// Le serveur peut renvoyer n'importe quoi dans ces données : seule une
/// valeur que l'application aurait pu écrire est reprise.
bool valeurAcceptee(String cle, Object? valeur) => switch (cle) {
      cleEmojiJaime =>
        valeur is String && valeur.length <= 32 && emojiJaimeAccepte(valeur),
      cleModeTheme =>
        valeur is String && const {'clair', 'sombre', 'systeme'}.contains(valeur),
      cleTailleTexte =>
        valeur is String && TailleTexte.values.any((t) => t.name == valeur),
      cleStatutPresence =>
        valeur is String && StatutChoisi.values.any((s) => s.name == valeur),
      cleArchives => valeur is List &&
          valeur.length <= 2000 &&
          valeur.every(
            (id) => id is String && id.startsWith('!') && id.length <= 255,
          ),
      _ => false,
    };

/// Lit le contenu de l'account data : `{cle: {valeur, le}}`. Une entrée
/// illisible est ignorée, comme si le serveur n'avait rien.
Map<String, ChoixDate> lirePreferencesDistantes(Map<String, Object?> contenu) {
  final distant = <String, ChoixDate>{};
  for (final cle in clesSynchronisees) {
    final entree = contenu[cle];
    if (entree is! Map) continue;
    final valeur = entree['valeur'];
    final le = entree['le'];
    if (le is! int || le < 0 || !valeurAcceptee(cle, valeur)) continue;
    distant[cle] = ChoixDate(
      valeur is List ? List<String>.from(valeur) : valeur as String,
      le,
    );
  }
  return distant;
}

/// Réglage par réglage, quelle valeur l'emporte entre cet appareil et le
/// serveur (donc les autres appareils) :
///
/// - un réglage choisi d'un seul côté passe de l'autre : une valeur par
///   défaut, jamais choisie, ne remplace jamais un choix ;
/// - choisi des deux côtés, le changement le plus récent l'emporte ;
/// - à égalité, ce qui arrive au premier lancement de la version qui
///   synchronise : deux choix d'avant, sans date. Le serveur l'emporte, donc
///   l'appareil mis à jour le premier ; sauf les archives, réunies, pour
///   qu'aucune conversation mise de côté ne revienne dans la liste.
///
/// [aEcrire] : ce que cet appareil doit reprendre ; [aPublier] : ce que le
/// serveur doit recevoir.
({Map<String, ChoixDate> aEcrire, Map<String, ChoixDate> aPublier})
    fusionnerPreferences({
  required Map<String, ChoixDate> local,
  required Map<String, ChoixDate> distant,
}) {
  final aEcrire = <String, ChoixDate>{};
  final aPublier = <String, ChoixDate>{};
  for (final cle in {...local.keys, ...distant.keys}) {
    final l = local[cle];
    final d = distant[cle];
    if (d == null) {
      aPublier[cle] = l!;
    } else if (l == null) {
      aEcrire[cle] = d;
    } else if (l.le > d.le) {
      aPublier[cle] = l;
    } else if (d.le > l.le) {
      aEcrire[cle] = d;
    } else if (cle == cleArchives) {
      final reunies = ChoixDate(
        {...l.valeur as List<String>, ...d.valeur as List<String>}.toList(),
        d.le,
      );
      if (!reunies.memeValeur(l)) aEcrire[cle] = reunies;
      if (!reunies.memeValeur(d)) aPublier[cle] = reunies;
    } else if (!l.memeValeur(d)) {
      aEcrire[cle] = d;
    }
  }
  return (aEcrire: aEcrire, aPublier: aPublier);
}
