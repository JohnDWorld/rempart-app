import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/plateforme.dart';

/// Les dossiers où un média DÉCHIFFRÉ passe le temps d'un usage.
const _dossiers = {
  'transcription',
  'lecture',
  'apercu',
  'enregistrement',
  'envoi',
  'compression',
  'pieces',
  'share_plus',
};

/// Efface ces copies, au démarrage et à la déconnexion.
///
/// Chacune n'était effacée qu'à l'usage suivant, ou jamais pour une pièce
/// partagée : une application tuée en route, ou une déconnexion, les laissait
/// lisibles. `cache/partage` reste : c'est ce qu'une autre application est en
/// train de nous remettre.
Future<void> effacerFichiersDechiffres() async {
  if (estWeb) return;
  try {
    for (final base in [
      await getApplicationSupportDirectory(),
      await getTemporaryDirectory(),
    ]) {
      if (!base.existsSync()) continue;
      for (final entree in base.listSync()) {
        final nom = entree.path.split(Platform.pathSeparator).last;
        // `vocal_` : un enregistrement interrompu.
        if (_dossiers.contains(nom) || nom.startsWith('vocal_')) {
          await entree.delete(recursive: true);
        }
      }
    }
  } catch (e) {
    debugPrint('Fichiers déchiffrés non effacés : $e');
  }
}
