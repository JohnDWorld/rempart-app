import 'package:matrix/matrix.dart';

/// Parti de cet appareil : le serveur ne rend la clé de transaction qu'à la
/// session qui a envoyé. Un message de moi venu d'ailleurs (autre appareil,
/// agent sur mon compte) attend donc comme les autres, sans quoi il décalait
/// la lecture.
bool partiDIci(Event event) => event.transactionId != null;

/// Ce que le fil montre pendant qu'on relit l'historique.
///
/// La liste tient sa place par rang : un message inséré en bas décalait l'écran
/// d'un cran. Ceux arrivés depuis qu'on a quitté le bas sont donc retenus
/// (REMPART-83). L'historique chargé en haut et ce qui part de cet appareil
/// passent toujours.
///
/// [fil] va du plus récent au plus ancien. [connus] tient les clés des messages
/// présents quand on a quitté le bas, `null` tant qu'on y est.
List<T> filRetenu<T>(
  List<T> fil,
  Set<String>? connus, {
  required String Function(T) cle,
  required bool Function(T) dIci,
}) {
  if (connus == null) return fil;
  // Aucun connu (fil entièrement remplacé après une coupure) : tout montrer
  // plutôt qu'un écran vide.
  final premierConnu = fil.indexWhere((m) => connus.contains(cle(m)));
  if (premierConnu <= 0) return fil;
  return [
    ...fil.take(premierConnu).where(dIci),
    ...fil.skip(premierConnu),
  ];
}
