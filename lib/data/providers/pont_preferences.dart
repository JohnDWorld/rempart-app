import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/preferences_compte.dart';
import '../services/statut_presence.dart';
import 'emoji_jaime.dart';
import 'mode_theme.dart';
import 'providers.dart';
import 'taille_texte.dart';

/// Relaie à l'interface les réglages qu'un autre appareil vient de changer.
///
/// [PreferencesCompte] vit hors du graphe Riverpod, comme `MatrixService` :
/// il écrit les nouvelles valeurs dans les préférences, ce pont les relit et
/// les pose dans les providers. Surveillé par `RempartApp`, il vit autant que
/// l'application.
final pontPreferencesProvider = Provider<void>((ref) {
  final abonnement =
      PreferencesCompte.instance.changements.listen((cles) async {
    if (cles.contains(cleModeTheme)) {
      ref.read(modeThemeProvider.notifier).state = await chargerModeTheme();
    }
    if (cles.contains(cleTailleTexte)) {
      ref.read(tailleTexteProvider.notifier).state = await chargerTailleTexte();
    }
    if (cles.contains(cleEmojiJaime)) {
      ref.read(emojiJaimeProvider.notifier).state = await chargerEmojiJaime();
    }
    if (cles.contains(cleStatutPresence)) {
      await StatutPresence.instance.recharger();
    }
    if (cles.contains(cleArchives)) {
      // La liste des conversations relit les archives à chaque passage.
      ref.read(matrixStateNotifierProvider.notifier).state++;
    }
  });
  ref.onDispose(() => unawaited(abonnement.cancel()));
});
