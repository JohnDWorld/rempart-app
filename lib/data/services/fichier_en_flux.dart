import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import '../../core/utils/aes_ctr_en_flux.dart';

/// Un document choisi sur l'appareil, lu sur le disque au moment de l'envoi
/// plutôt que chargé en mémoire.
///
/// `bytes` reste vide : tout chemin qui les lirait enverrait un fichier vide,
/// d'où [MatrixService] qui aiguille ce type vers [televerserEnFlux].
class FichierSurDisque extends MatrixFile {
  FichierSurDisque({
    required this.chemin,
    required this.taille,
    required super.name,
    super.mimeType,
  }) : super(bytes: Uint8List(0));

  final String chemin;
  final int taille;

  @override
  int get size => taille;
}

/// Le fichier [chemin] prêt à envoyer : sur le disque si c'est un document
/// (APK, PDF, archive...), en mémoire si c'est une photo, une vidéo ou un
/// son, dont le traitement (métadonnées, compression, vignette, durée) a
/// besoin des octets.
Future<MatrixFile> fichierAEnvoyer(
  String chemin, {
  required String nom,
  String? mime,
}) async {
  final surDisque = FichierSurDisque(
    chemin: chemin,
    taille: await File(chemin).length(),
    name: nom,
    mimeType: mime,
  );
  if (!RegExp('^(image|video|audio)/').hasMatch(surDisque.mimeType)) {
    return surDisque;
  }
  return MatrixFile.fromMimeType(
    bytes: await File(chemin).readAsBytes(),
    name: nom,
    mimeType: mime,
  );
}

Uint8List _vodozemac(Uint8List morceau, Uint8List cle, Uint8List iv) =>
    vod.CryptoUtils.aesCtr(input: morceau, key: cle, iv: iv);

Uint8List _aleatoire(int n) {
  final rng = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => rng.nextInt(256)));
}

String _base64SansRemplissage(List<int> octets) =>
    base64.encode(octets).replaceAll('=', '');

/// Sans nouvelles du réseau pendant ce temps, l'envoi ou la réception
/// s'arrête au lieu de laisser le bandeau tourner pour toujours.
const silenceMax = Duration(seconds: 60);

/// Chiffre (dans un salon chiffré) et téléverse [fichier] en flux.
///
/// Un morceau d'un mégaoctet à la fois en mémoire, au lieu de trois ou quatre
/// copies du fichier entier par le SDK. Mêmes règles que lui : un fichier
/// chiffré part sous le nom « crypt », pour que le serveur n'apprenne pas
/// son vrai nom. Rend l'adresse `mxc` et, s'il est chiffré, la clé, l'IV et
/// l'empreinte du chiffré, à poser dans le message.
///
/// Un client HTTP à part, et non celui du SDK : la garde le ferme quand plus
/// rien ne part depuis [silenceMax], ce qui couperait aussi la
/// synchronisation s'il était partagé.
Future<(Uri, EncryptedFile?)> televerserEnFlux({
  required Uri serveur,
  required String jeton,
  required FichierSurDisque fichier,
  required bool chiffrer,
  void Function(int envoyes)? progression,
  http.Client? client,
  AesCtr aesCtr = _vodozemac,
}) async {
  final cle = _aleatoire(32);
  // Les 64 bits bas, le compteur, partent de zéro, comme chez Element : un
  // client qui n'incrémente que ceux-là lit le même fichier.
  final iv = Uint8List(16)..setAll(0, _aleatoire(8));
  final empreinte = _Recueil();
  final hachage = sha256.startChunkedConversion(empreinte);

  final reseau = client ?? http.Client();
  Timer? garde;
  void relancerGarde() {
    garde?.cancel();
    garde = Timer(silenceMax, reseau.close);
  }

  final lecture = File(fichier.chemin).openRead();
  final source = chiffrer
      ? aesCtrEnFlux(lecture, cle: cle, iv: iv, aesCtr: aesCtr)
      : lecture;
  var envoyes = 0;
  Stream<List<int>> corps() async* {
    await for (final morceau in source) {
      if (chiffrer) hachage.add(morceau);
      // Le générateur reprend quand le réseau a pris le morceau précédent :
      // le compte suit ce qui est parti, pas ce qui attend en mémoire.
      yield morceau;
      envoyes += morceau.length;
      relancerGarde();
      progression?.call(envoyes);
    }
  }

  final requete = _RequeteEnFlux(
    'POST',
    serveur.resolveUri(
      Uri(
        path: '_matrix/media/v3/upload',
        queryParameters: {'filename': chiffrer ? 'crypt' : fichier.name},
      ),
    ),
    corps(),
  )
    ..contentLength = fichier.taille
    ..headers['authorization'] = 'Bearer $jeton'
    ..headers['content-type'] =
        chiffrer ? 'application/octet-stream' : fichier.mimeType;
  try {
    relancerGarde();
    final reponse = await reseau.send(requete);
    final octets = await reponse.stream.toBytes();
    if (reponse.statusCode != 200) _refus(reponse, octets);
    final mxc = Uri.parse(
      (jsonDecode(utf8.decode(octets)) as Map)['content_uri'] as String,
    );
    if (!chiffrer) return (mxc, null);
    hachage.close();
    return (
      mxc,
      EncryptedFile(
        data: Uint8List(0),
        k: base64Url.encode(cle).replaceAll('=', ''),
        iv: _base64SansRemplissage(iv),
        sha256: _base64SansRemplissage(empreinte.valeur!.bytes),
      ),
    );
  } on http.ClientException {
    if (garde?.isActive == false) {
      throw TimeoutException('aucun octet envoyé depuis 60 s');
    }
    rethrow;
  } finally {
    garde?.cancel();
    if (client == null) reseau.close();
  }
}

/// Télécharge la pièce jointe de [event] dans [destination], déchiffrée en
/// flux : un morceau à la fois en mémoire, quelle que soit sa taille.
///
/// L'empreinte du chiffré est vérifiée à la fin, comme le fait le SDK ; si
/// elle ne correspond pas, le fichier est effacé et l'erreur levée.
Future<void> telechargerPieceJointe(
  Event event,
  File destination, {
  void Function(int recus, int? total)? progression,
}) async {
  final client = event.room.client;
  final mxc = event.attachmentMxcUrl;
  if (mxc == null) throw StateError('pas de pièce jointe');
  await telechargerEnFlux(
    url: await mxc.getDownloadUri(client),
    jeton: client.accessToken,
    fichierChiffre: event.content.tryGetMap<String, Object?>('file'),
    total: event.infoMap.tryGet<int>('size'),
    destination: destination,
    progression: progression,
    client: client.httpClient,
  );
}

/// Le cœur de [telechargerPieceJointe], séparé de l'événement pour les tests.
Future<void> telechargerEnFlux({
  required Uri url,
  required String? jeton,
  required Map<String, Object?>? fichierChiffre,
  required File destination,
  required http.Client client,
  int? total,
  void Function(int recus, int? total)? progression,
  AesCtr aesCtr = _vodozemac,
}) async {
  final requete = http.Request('GET', url);
  if (jeton != null) requete.headers['authorization'] = 'Bearer $jeton';
  final reponse = await client.send(requete);
  if (reponse.statusCode != 200) {
    _refus(reponse, await reponse.stream.toBytes());
  }

  final empreinte = _Recueil();
  final hachage = sha256.startChunkedConversion(empreinte);
  var recus = 0;
  final arrivee = reponse.stream.timeout(silenceMax).map((morceau) {
    hachage.add(morceau);
    recus += morceau.length;
    progression?.call(recus, total);
    return morceau;
  });
  final Stream<List<int>> clair;
  String? attendue;
  if (fichierChiffre == null) {
    clair = arrivee;
  } else {
    final cle = fichierChiffre.tryGetMap<String, Object?>('key')?.tryGet<String>('k');
    final iv = fichierChiffre.tryGet<String>('iv');
    attendue = fichierChiffre
        .tryGetMap<String, Object?>('hashes')
        ?.tryGet<String>('sha256');
    if (cle == null || iv == null || attendue == null) {
      throw StateError('clé de la pièce jointe incomplète');
    }
    clair = aesCtrEnFlux(
      arrivee,
      cle: base64Url.decode(base64Url.normalize(cle)),
      iv: base64.decode(base64.normalize(iv)),
      aesCtr: aesCtr,
    );
  }

  final sortie = destination.openWrite();
  try {
    await sortie.addStream(clair);
    await sortie.close();
    hachage.close();
    if (attendue != null &&
        base64.normalize(attendue) != base64.encode(empreinte.valeur!.bytes)) {
      throw StateError('pièce jointe altérée : empreinte différente');
    }
  } catch (_) {
    try {
      await sortie.close();
    } catch (_) {}
    if (await destination.exists()) await destination.delete();
    rethrow;
  }
}

Never _refus(http.BaseResponse reponse, Uint8List corps) {
  try {
    final json = jsonDecode(utf8.decode(corps));
    if (json is Map<String, Object?> && json['errcode'] != null) {
      throw MatrixException.fromJson(json);
    }
  } on FormatException catch (_) {}
  // Pas de réponse Matrix : c'est le proxy qui parle. Son refus (4xx) ne
  // changera pas en attendant, et le prendre pour une coupure retentait le
  // fichier sans fin, en retenant tous les messages du salon derrière lui.
  final code = reponse.statusCode;
  if (code >= 400 && code < 500 && code != 408 && code != 429) {
    throw MatrixException.fromJson({
      'errcode': code == 413 ? 'M_TOO_LARGE' : 'M_UNKNOWN',
      'error': 'HTTP $code',
    });
  }
  throw http.ClientException('HTTP $code', reponse.request?.url);
}

/// Requête dont le corps est un flux tiré à la demande : le client HTTP ne
/// demande le morceau suivant que quand le précédent est parti.
class _RequeteEnFlux extends http.BaseRequest {
  _RequeteEnFlux(super.method, super.url, this._corps);

  final Stream<List<int>> _corps;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_corps);
  }
}

class _Recueil implements Sink<Digest> {
  Digest? valeur;

  @override
  void add(Digest data) => valeur = data;

  @override
  void close() {}
}

/// Android : enregistrer un fichier déjà sur le disque et l'ouvrir ensuite
/// (moitié native dans `MainActivity`, canal `rempart/fichier`).
///
/// `FilePicker.saveFile` ne prend que des octets, qui passaient en entier par
/// le canal puis par la mémoire de Java ; ici, la copie se fait côté natif,
/// par flux, depuis le fichier déchiffré.
abstract final class FichiersAndroid {
  static const _canal = MethodChannel('rempart/fichier');

  /// « Enregistrer sous » du système ; rend l'adresse du document créé, ou
  /// null si l'utilisateur renonce.
  static Future<String?> enregistrerSous(
    String chemin, {
    required String nom,
    required String mime,
  }) =>
      _canal.invokeMethod<String>(
        'enregistrerSous',
        {'chemin': chemin, 'nom': nom, 'mime': mime},
      );

  /// Ouvre le document avec l'application qu'Android propose ; faux si
  /// aucune ne sait le faire.
  static Future<bool> ouvrir(String adresse, String mime) async =>
      await _canal.invokeMethod<bool>(
        'ouvrir',
        {'adresse': adresse, 'mime': mime},
      ) ??
      false;
}
