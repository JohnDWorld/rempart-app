import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Ce qui précède le brouillon dans la liste des conversations.
///
/// Le texte commencé prend la place du dernier message, comme sur WhatsApp :
/// ce qu'on a à finir compte plus que ce qu'on a déjà lu.
const prefixeBrouillon = 'Brouillon : ';

/// Un message commencé et non envoyé, propre à une conversation.
///
/// Il ne vit que sur l'appareil et ne part jamais au serveur : c'est du texte
/// en clair, qui n'a pas encore été chiffré pour qui que ce soit.
@immutable
class Brouillon {
  const Brouillon({required this.texte, this.reponseA});

  /// Relit un brouillon enregistré, ou rend `null` si rien n'y est lisible.
  ///
  /// Prudence délibérée : un fichier écrit par une version antérieure (ou
  /// abîmé) ne doit pas empêcher l'ouverture d'une conversation. Ce qui ne se
  /// relit pas est oublié, sans bruit.
  static Brouillon? depuisJson(Object? brut) {
    if (brut is! Map) return null;
    final texte = brut['texte'];
    if (texte is! String || texte.trim().isEmpty) return null;
    final reponseA = brut['reponse_a'];
    return Brouillon(
      texte: texte,
      reponseA: reponseA is String && reponseA.isNotEmpty ? reponseA : null,
    );
  }

  /// Le texte tel qu'il a été tapé, retours à la ligne compris.
  final String texte;

  /// L'identifiant du message cité, s'il y en a un : le brouillon garde la
  /// citation, sans quoi revenir dans la conversation perdrait à quoi l'on
  /// répondait.
  final String? reponseA;

  /// Un brouillon vide n'existe pas : vider le champ efface le brouillon.
  bool get estVide => texte.trim().isEmpty;

  /// Le texte réduit à une ligne, pour la liste des conversations : un
  /// brouillon de plusieurs paragraphes y tiendrait sinon sur la première
  /// ligne seule, souvent vide.
  String get apercu => texte.trim().replaceAll(RegExp(r'\s+'), ' ');

  Map<String, Object?> versJson() => {
        'texte': texte,
        if (reponseA != null) 'reponse_a': reponseA,
      };

  @override
  bool operator ==(Object other) =>
      other is Brouillon && other.texte == texte && other.reponseA == reponseA;

  @override
  int get hashCode => Object.hash(texte, reponseA);

  @override
  String toString() => 'Brouillon(${texte.length} caractères, $reponseA)';
}

/// Version du format enregistré : elle permettra d'en changer sans prendre un
/// fichier d'hier pour un fichier d'aujourd'hui.
const _versionDossier = 1;

/// Le dossier de brouillons, tel qu'il s'écrit sur l'appareil.
String encoderBrouillons(Map<String, Brouillon> brouillons) => jsonEncode({
      'version': _versionDossier,
      'brouillons': {
        for (final entree in brouillons.entries)
          entree.key: entree.value.versJson(),
      },
    });

/// Le dossier de brouillons, tel qu'il se relit.
///
/// Rien de lisible, rien de gardé : un fichier tronqué ou d'un autre format
/// rend un dossier vide plutôt qu'une exception au démarrage.
Map<String, Brouillon> decoderBrouillons(String? contenu) {
  if (contenu == null || contenu.trim().isEmpty) return {};
  Object? brut;
  try {
    brut = jsonDecode(contenu);
  } catch (e) {
    debugPrint('Brouillons: dossier illisible, oublié ($e)');
    return {};
  }
  if (brut is! Map || brut['version'] != _versionDossier) return {};
  final dossier = brut['brouillons'];
  if (dossier is! Map) return {};
  final brouillons = <String, Brouillon>{};
  for (final entree in dossier.entries) {
    final cle = entree.key;
    final brouillon = Brouillon.depuisJson(entree.value);
    if (cle is String && cle.isNotEmpty && brouillon != null) {
      brouillons[cle] = brouillon;
    }
  }
  return brouillons;
}
