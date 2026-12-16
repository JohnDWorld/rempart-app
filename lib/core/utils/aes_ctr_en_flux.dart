import 'dart:typed_data';

/// Un morceau chiffré ou déchiffré d'un seul tenant (AES-CTR est symétrique).
typedef AesCtr = Uint8List Function(Uint8List morceau, Uint8List cle, Uint8List iv);

/// Chiffre ou déchiffre un flux par morceaux : la mémoire reste bornée à un
/// morceau, quelle que soit la taille du fichier.
///
/// Le SDK chiffre une pièce jointe d'un bloc : un APK de 110 Mo occupait sa
/// taille en clair, autant chiffré, puis encore une copie à l'envoi. Ici,
/// chaque morceau commence sur une frontière de bloc AES (16 octets), avec le
/// compteur avancé d'autant ([ivDuBloc]) : le résultat est identique, octet
/// pour octet, à un chiffrement d'un seul tenant, donc lisible par tout
/// client Matrix.
Stream<Uint8List> aesCtrEnFlux(
  Stream<List<int>> source, {
  required Uint8List cle,
  required Uint8List iv,
  required AesCtr aesCtr,
  int taille = 1 << 20,
}) async* {
  assert(taille > 0 && taille % 16 == 0, 'un multiple de 16 octets');
  final tampon = BytesBuilder(copy: false);
  var bloc = 0;
  await for (final arrivee in source) {
    tampon.add(arrivee);
    if (tampon.length < taille) continue;
    final tout = tampon.takeBytes();
    final aligne = tout.length - tout.length % 16;
    yield aesCtr(Uint8List.sublistView(tout, 0, aligne), cle, ivDuBloc(iv, bloc));
    bloc += aligne ~/ 16;
    if (aligne < tout.length) tampon.add(Uint8List.sublistView(tout, aligne));
  }
  final reste = tampon.takeBytes();
  if (reste.isNotEmpty) yield aesCtr(reste, cle, ivDuBloc(iv, bloc));
}

/// Le bloc de compteur du [bloc]-ième bloc : l'IV lu comme un entier de 128
/// bits gros-boutiste, plus [bloc], retenue comprise.
Uint8List ivDuBloc(Uint8List iv, int bloc) {
  final sortie = Uint8List.fromList(iv);
  var retenue = bloc;
  for (var i = 15; i >= 0 && retenue > 0; i--) {
    final somme = sortie[i] + (retenue & 0xff);
    sortie[i] = somme & 0xff;
    retenue = (retenue >> 8) + (somme >> 8);
  }
  return sortie;
}
