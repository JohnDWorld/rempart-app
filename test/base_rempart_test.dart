import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/base_rempart.dart';

/// Le SDK garde le fichier d'un envoi sous `cache://file/<transaction>` :
/// l'écho du message l'affiche, `Event.sendAgain` le relit, et l'envoi est
/// annulé (contenu vidé) s'il n'y est plus. La base de Rempart le tient sur
/// le disque, pour qu'un média en attente du réseau survive au redémarrage.
void main() {
  late Directory dossier;
  final fichier = Uri(scheme: 'cache', host: 'file', path: 'tx1');
  final octets = Uint8List.fromList([1, 2, 3]);

  setUp(() => dossier = Directory.systemTemp.createTempSync('envois'));
  tearDown(() => dossier.deleteSync(recursive: true));

  BaseRempart base() =>
      BaseRempart('essai', dossier: Directory('${dossier.path}/envois'));

  test('le cache d’envoi se garde, survit au redémarrage, s’efface', () async {
    await base().storeFile(fichier, octets, 0);
    // Une autre instance, comme après la fermeture de l'application.
    expect(await base().getFile(fichier), octets);
    expect(await base().deleteFile(fichier), isTrue);
    expect(await base().getFile(fichier), isNull);
  });

  test('seuls restent les fichiers des envois en attente', () async {
    final b = base();
    await b.storeFile(fichier, octets, 0);
    final orphelin = Uri(scheme: 'cache', host: 'thumbnail', path: 'tx2');
    await b.storeFile(orphelin, octets, 0);
    await b.fichierEnvoi('fichier', 'tx1').writeAsBytes(octets);

    await b.garderSeulement({'tx1'});

    expect(await b.getFile(fichier), octets);
    expect(await b.fichierEnvoi('fichier', 'tx1').exists(), isTrue);
    expect(await b.getFile(orphelin), isNull);
  });

  test('un média reçu ne se garde toujours pas sur le téléphone', () async {
    final mxc = Uri.parse('mxc://serveur/abc');
    await base().storeFile(mxc, Uint8List.fromList([1]), 0);
    expect(await base().getFile(mxc), isNull);
  });
}
