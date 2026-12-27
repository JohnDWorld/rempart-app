import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:rempart_app/data/services/fichiers_dechiffres.dart';

class _Dossiers extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _Dossiers(this.racine);
  final String racine;

  @override
  Future<String?> getTemporaryPath() async => '$racine/cache';
  @override
  Future<String?> getApplicationSupportPath() async => '$racine/files';
}

void main() {
  test('les copies déchiffrées partent, le reste demeure', () async {
    final racine = Directory.systemTemp.createTempSync('rempart');
    addTearDown(() => racine.deleteSync(recursive: true));
    PathProviderPlatform.instance = _Dossiers(racine.path);

    File poser(String chemin) =>
        File('${racine.path}/$chemin')..createSync(recursive: true);

    final dechiffres = [
      poser('files/transcription/1.m4a'),
      poser('files/lecture/video-a.mp4'),
      poser('files/apercu/document.pdf'),
      poser('files/enregistrement/facture.pdf'),
      poser('files/envoi/video-1'),
      poser('files/compression/entree'),
      poser('cache/lecture/video-b.mp4'),
      poser('cache/pieces/photo.jpg'),
      poser('cache/share_plus/photo.jpg'),
      poser('cache/vocal_123.m4a'),
    ];
    final gardes = [
      // Un partage entrant qu'on est en train de recevoir.
      poser('cache/partage/recu.jpg'),
      poser('files/vocaux_notif/a.m4a'),
      poser('files/autre.txt'),
    ];

    await effacerFichiersDechiffres();

    expect(dechiffres.where((f) => f.existsSync()), isEmpty);
    expect(gardes.every((f) => f.existsSync()), isTrue);
  });
}
