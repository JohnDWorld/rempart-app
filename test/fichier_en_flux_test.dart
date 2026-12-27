import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:rempart_app/core/utils/aes_ctr_en_flux.dart';
import 'package:rempart_app/core/utils/envois_en_attente.dart';
import 'package:rempart_app/data/services/fichier_en_flux.dart';

/// AES-CTR en Dart pur : vodozemac, natif, ne se charge pas dans un test.
Uint8List aesCtrPc(Uint8List morceau, Uint8List cle, Uint8List iv) =>
    (pc.CTRStreamCipher(pc.AESEngine())
          ..init(false, pc.ParametersWithIV(pc.KeyParameter(cle), iv)))
        .process(morceau);

Uint8List hex(String s) => Uint8List.fromList([
      for (var i = 0; i < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16),
    ]);

Uint8List aleatoire(int n, int graine) {
  final rng = Random(graine);
  return Uint8List.fromList(List.generate(n, (_) => rng.nextInt(256)));
}

/// Découpe [octets] en arrivées de tailles irrégulières, comme le réseau.
Stream<List<int>> irregulier(Uint8List octets, int graine) async* {
  final rng = Random(graine);
  var i = 0;
  while (i < octets.length) {
    final n = min(1 + rng.nextInt(97), octets.length - i);
    yield octets.sublist(i, i + n);
    i += n;
  }
}

Future<Uint8List> toutLire(Stream<List<int>> flux) async {
  final b = BytesBuilder();
  await flux.forEach(b.add);
  return b.takeBytes();
}

void main() {
  test('le compteur avance avec retenue sur 128 bits', () {
    expect(ivDuBloc(hex('000000000000000000000000000000ff'), 1),
        hex('00000000000000000000000000000100'));
    expect(ivDuBloc(hex('ffffffffffffffffffffffffffffffff'), 1), Uint8List(16));
    expect(ivDuBloc(hex('00000000000000000000000000000000'), 0x10203),
        hex('00000000000000000000000000010203'));
  });

  // NIST SP 800-38A, F.5.5 (CTR-AES256.Encrypt) : le compteur de départ
  // passe f0..feff à f0..ff00 au deuxième bloc, ce qui éprouve la retenue.
  final cle = hex(
      '603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4');
  final iv = hex('f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff');
  final clair = hex('6bc1bee22e409f96e93d7e117393172a'
      'ae2d8a571e03ac9c9eb76fac45af8e51'
      '30c81c46a35ce411e5fbc1191a0a52ef'
      'f69f2445df4f9b17ad2b417be66c3710');
  final chiffreNist = hex('601ec313775789a5b7a7f504bbf3d228'
      'f443e3ca4d62b59aca84e990cacaf5c5'
      '2b0930daa23de94ce87017ba2d84988d'
      'dfc9c58db67aada613c2dd08457941a6');

  test('morceau par morceau = vecteur officiel du NIST', () async {
    expect(aesCtrPc(clair, cle, iv), chiffreNist);
    final parBloc = await toutLire(aesCtrEnFlux(
      irregulier(clair, 1),
      cle: cle,
      iv: iv,
      aesCtr: aesCtrPc,
      taille: 16,
    ));
    expect(parBloc, chiffreNist);
  });

  test('un fichier quelconque, en morceaux irréguliers, = un seul tenant',
      () async {
    final donnees = aleatoire(5000, 2);
    final enFlux = await toutLire(aesCtrEnFlux(
      irregulier(donnees, 3),
      cle: cle,
      iv: iv,
      aesCtr: aesCtrPc,
      taille: 64,
    ));
    expect(enFlux, aesCtrPc(donnees, cle, iv));
  });

  group('aller-retour par le serveur', () {
    late Directory dossier;
    late File source;
    final donnees = aleatoire(300000, 4);

    setUp(() async {
      dossier = await Directory.systemTemp.createTemp('flux');
      source = File('${dossier.path}/app.apk')..writeAsBytesSync(donnees);
    });
    tearDown(() => dossier.delete(recursive: true));

    Future<(Uri, EncryptedFile?, http.BaseRequest, Uint8List, int)> envoyer({
      required bool chiffrer,
    }) async {
      late http.BaseRequest requete;
      late Uint8List corps;
      var dernier = 0;
      final serveur = MockClient.streaming((r, flux) async {
        requete = r;
        corps = await flux.toBytes();
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"content_uri":"mxc://hs.test/abc"}')),
          200,
        );
      });
      final (mxc, chiffre) = await televerserEnFlux(
        serveur: Uri.parse('https://hs.test'),
        jeton: 'jeton',
        fichier: FichierSurDisque(
          chemin: source.path,
          taille: donnees.length,
          name: 'app.apk',
        ),
        chiffrer: chiffrer,
        progression: (n) => dernier = n,
        client: serveur,
        aesCtr: aesCtrPc,
      );
      return (mxc, chiffre, requete, corps, dernier);
    }

    test('chiffré : le serveur ne voit ni le contenu ni le nom', () async {
      final (mxc, chiffre, requete, corps, dernier) =
          await envoyer(chiffrer: true);
      expect(mxc, Uri.parse('mxc://hs.test/abc'));
      expect(requete.url.queryParameters['filename'], 'crypt');
      expect(requete.headers['authorization'], 'Bearer jeton');
      expect(requete.contentLength, donnees.length);
      expect(dernier, donnees.length);
      expect(corps, isNot(donnees));
      // Ce que lira le destinataire : la clé et l'IV du message, et
      // l'empreinte du chiffré, vérifiée avant de déchiffrer.
      expect(chiffre!.sha256,
          base64.encode(sha256.convert(corps).bytes).replaceAll('=', ''));
      final k = base64Url.decode(base64Url.normalize(chiffre.k));
      final v = base64.decode(base64.normalize(chiffre.iv));
      expect(v.sublist(8), Uint8List(8), reason: 'compteur à zéro');
      expect(aesCtrPc(corps, k, v), donnees);

      // Et notre propre réception le relit, en flux.
      final recu = File('${dossier.path}/recu');
      await telechargerEnFlux(
        url: Uri.parse('https://hs.test/dl'),
        jeton: 'jeton',
        fichierChiffre: {
          'key': {'k': chiffre.k},
          'iv': chiffre.iv,
          'hashes': {'sha256': chiffre.sha256},
        },
        destination: recu,
        client: MockClient.streaming(
          (r, _) async => http.StreamedResponse(irregulier(corps, 5), 200),
        ),
        aesCtr: aesCtrPc,
      );
      expect(recu.readAsBytesSync(), donnees);
    });

    test('non chiffré (salon d’un bot) : tel quel, sous son nom', () async {
      final (_, chiffre, requete, corps, _) = await envoyer(chiffrer: false);
      expect(chiffre, isNull);
      expect(requete.url.queryParameters['filename'], 'app.apk');
      expect(requete.headers['content-type'],
          'application/vnd.android.package-archive');
      expect(corps, donnees);
    });

    test('empreinte fausse : refus, et rien ne reste sur le disque', () async {
      final recu = File('${dossier.path}/recu');
      final chiffre = aesCtrPc(donnees, cle, iv);
      final appel = telechargerEnFlux(
        url: Uri.parse('https://hs.test/dl'),
        jeton: null,
        fichierChiffre: {
          'key': {'k': base64Url.encode(cle).replaceAll('=', '')},
          'iv': base64.encode(iv).replaceAll('=', ''),
          'hashes': {'sha256': base64.encode(Uint8List(32))},
        },
        destination: recu,
        client: MockClient.streaming(
          (r, _) async => http.StreamedResponse(Stream.value(chiffre), 200),
        ),
        aesCtr: aesCtrPc,
      );
      await expectLater(appel, throwsStateError);
      expect(recu.existsSync(), isFalse);
    });

    test('trop volumineux : l’erreur Matrix remonte telle quelle', () async {
      final serveur = MockClient.streaming((r, flux) async {
        await flux.drain<void>();
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"errcode":"M_TOO_LARGE","error":"x"}')),
          413,
        );
      });
      final appel = televerserEnFlux(
        serveur: Uri.parse('https://hs.test'),
        jeton: 'jeton',
        fichier: FichierSurDisque(
          chemin: source.path,
          taille: donnees.length,
          name: 'app.apk',
        ),
        chiffrer: true,
        client: serveur,
        aesCtr: aesCtrPc,
      );
      await expectLater(appel, throwsA(isA<MatrixException>()));
    });

    // Un proxy ne répond pas en Matrix. Ses refus se prenaient pour des
    // coupures : le document était retenté sans fin et retenait la file du
    // salon (REMPART-95).
    Future<Object> refusDuProxy(int code) async {
      final serveur = MockClient.streaming((r, flux) async {
        await flux.drain<void>();
        return http.StreamedResponse(
          Stream.value(utf8.encode('<html>$code</html>')),
          code,
        );
      });
      try {
        await televerserEnFlux(
          serveur: Uri.parse('https://hs.test'),
          jeton: 'jeton',
          fichier: FichierSurDisque(
            chemin: source.path,
            taille: donnees.length,
            name: 'app.apk',
          ),
          chiffrer: false,
          client: serveur,
        );
      } catch (e) {
        return e;
      }
      return 'aucune erreur';
    }

    test('un refus du proxy est définitif, une panne s’attend', () async {
      for (final code in [400, 403, 413]) {
        final e = await refusDuProxy(code);
        expect(estUnePanneReseau(e), isFalse, reason: '$code');
      }
      for (final code in [408, 429, 502, 503, 504]) {
        final e = await refusDuProxy(code);
        expect(estUnePanneReseau(e), isTrue, reason: '$code');
      }
      expect((await refusDuProxy(413) as MatrixException).errcode,
          'M_TOO_LARGE');
    });
  });
}
