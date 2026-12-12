import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/brouillon.dart';
import '../services/brouillons.dart';

/// Le dossier de brouillons de l'application. Surchargé en test.
final brouillonsServiceProvider =
    Provider<Brouillons>((ref) => Brouillons.instance);

/// Les brouillons de chaque conversation, pour la liste.
///
/// Le dossier vit hors du graphe Riverpod, comme `MatrixService` (voir
/// CLAUDE.md, « Singletons hors Riverpod ») : le provider se réinvalide à son
/// signal. Une tuile n'écoute que SON entrée (`select`), sinon chaque lettre
/// tapée redessinerait toute la liste sur un écran large, où la liste et la
/// conversation sont côte à côte.
final brouillonsProvider = Provider<Map<String, Brouillon>>((ref) {
  final brouillons = ref.watch(brouillonsServiceProvider);
  void surChangement() => ref.invalidateSelf();
  brouillons.changements.addListener(surChangement);
  ref.onDispose(() => brouillons.changements.removeListener(surChangement));
  return brouillons.tous;
});
