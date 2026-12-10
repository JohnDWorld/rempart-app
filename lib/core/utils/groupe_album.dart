import 'package:matrix/matrix.dart' as matrix;

import '../../data/models/matrix_extensions.dart';

/// Regroupe les médias d'un même envoi, en laissant le reste tel quel.
///
/// Rend une liste de groupes : un seul événement pour un message ordinaire,
/// plusieurs pour des photos parties ensemble. L'ordre de la liste d'entrée est
/// conservé, y compris celui, inversé, du fil de discussion.
///
/// Seuls les événements **voisins** sont réunis : un message glissé entre deux
/// photos coupe le groupe. Sans quoi une grille rassemblerait des images que
/// l'on n'a pas vues côte à côte, et l'ordre du fil deviendrait faux.
///
/// Seules les photos et les vidéos entrent dans une mosaïque. Un fichier ou
/// un vocal parti dans le même envoi porte la marque d'album, mais il
/// s'affiche à part, comme un fichier. Sans quoi la mosaïque le dessinait
/// en image cassée.
List<List<matrix.Event>> grouperParAlbum(List<matrix.Event> evenements) {
  String? albumDe(matrix.Event e) =>
      e.isImageMessage || e.isVideoMessage ? e.albumId : null;

  final groupes = <List<matrix.Event>>[];
  for (final evenement in evenements) {
    final album = albumDe(evenement);
    final precedent = groupes.isEmpty ? null : groupes.last;

    final memeAlbum = album != null &&
        precedent != null &&
        albumDe(precedent.first) == album &&
        // Même expéditeur : deux personnes ne partagent pas un album, et un
        // identifiant qui se répéterait par accident ne doit pas les mêler.
        precedent.first.senderId == evenement.senderId;

    if (memeAlbum) {
      precedent.add(evenement);
    } else {
      groupes.add([evenement]);
    }
  }
  return groupes;
}
