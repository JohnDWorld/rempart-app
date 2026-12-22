import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/update_service.dart';

/// La lecture du manifeste par la 1.0.0+166 et ses aînées, recopiée telle
/// quelle : c'est ce qui tourne sur les téléphones à mettre à jour, et cela ne
/// changera plus.
({String url, String sha256, int taille}) lectureDeLa166(
  Map<String, dynamic> json,
) =>
    (
      url: json['url'] as String,
      sha256: ((json['sha256'] as String?) ?? '').toLowerCase(),
      taille: (json['size'] as num?)?.toInt() ?? 0,
    );

void main() {
  late Directory dossier;
  late File universel;
  late File arm64;
  late Map<String, dynamic> manifeste;

  setUpAll(() async {
    dossier = await Directory.systemTemp.createTemp('maj_abi');
    universel = File('${dossier.path}/rempart-167.apk')
      ..writeAsBytesSync(List.filled(3000, 1));
    arm64 = File('${dossier.path}/rempart-167-arm64-v8a.apk')
      ..writeAsBytesSync(List.filled(1000, 2));
    // Le vrai script de publication, pas une copie de son format.
    final r = await Process.run('python3', [
      '../rempart-backend/scripts/manifeste_maj.py',
      '--base-url', 'https://maj.rempart.test/',
      '--version-code', '167',
      '--version-name', '1.0.0',
      '--notes', 'Essai',
      '--universel', universel.path,
      '--abi', 'arm64-v8a', arm64.path,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    manifeste = jsonDecode(r.stdout as String) as Map<String, dynamic>;
  });

  tearDownAll(() => dossier.delete(recursive: true));

  String empreinte(File f) => sha256.convert(f.readAsBytesSync()).toString();

  test('la 166 lit le nouveau manifeste et trouve l APK universel', () {
    final apk = lectureDeLa166(manifeste);
    expect(apk.url, 'https://maj.rempart.test/rempart-167.apk');
    expect(apk.sha256, empreinte(universel));
    expect(apk.taille, 3000);
    expect((manifeste['versionCode'] as num).toInt(), 167);
  });

  test('un téléphone arm64 prend l APK arm64', () {
    final v = VersionDisponible.fromJson(manifeste, abi: 'arm64-v8a');
    expect(v.url, 'https://maj.rempart.test/rempart-167-arm64-v8a.apk');
    expect(v.sha256, empreinte(arm64));
    expect(v.taille, 1000);
    expect(v.versionCode, 167);
    expect(v.notes, 'Essai');
  });

  test('sans APK pour son architecture, c est l universel', () {
    for (final abi in ['armeabi-v7a', 'x86_64', null]) {
      final v = VersionDisponible.fromJson(manifeste, abi: abi);
      expect(v.url, 'https://maj.rempart.test/rempart-167.apk', reason: abi);
      expect(v.sha256, empreinte(universel), reason: abi);
    }
  });

  test('un manifeste d avant le découpage se lit toujours', () {
    final v = VersionDisponible.fromJson(
      {
        'versionCode': 166,
        'url': 'https://maj.rempart.test/rempart-166.apk',
        'sha256': 'ABC',
        'size': 5,
      },
      abi: 'arm64-v8a',
    );
    expect(v.url, 'https://maj.rempart.test/rempart-166.apk');
    expect(v.sha256, 'abc');
  });
}
