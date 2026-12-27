import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:matrix/matrix.dart';

const _suites = #suitesDEcriture;

/// Depuis une écriture de la base : [suite] sera appelée à sa fin, avec vrai
/// si elle a tenu.
void apresLEcriture(void Function(bool ecrite) suite) =>
    (Zone.current[_suites] as List<void Function(bool)>?)?.add(suite);

/// Les écritures de la base disent si elles ont tenu : le SDK n'en dit rien,
/// et `ClientRempart` en a besoin pour ses envois.
mixin EcrituresSuivies on MatrixSdkDatabase {
  @override
  Future<void> transaction(Future<void> Function() action) async {
    final suites = <void Function(bool)>[];
    var ecrite = false;
    try {
      await runZoned(
        () => super.transaction(action),
        zoneValues: {_suites: suites},
      );
      ecrite = true;
    } finally {
      for (final suite in suites) {
        suite(ecrite);
      }
    }
  }
}

/// La base du SDK sur le web (IndexedDB).
class BaseRempartWeb extends MatrixSdkDatabase with EcrituresSuivies {
  BaseRempartWeb(super.name) : super.buildWithoutOpen();
}

/// La base du SDK, avec le cache d'envoi tenu sur le disque.
///
/// Pendant qu'un média part, le SDK garde le fichier sous
/// `cache://file/<transaction>` : c'est ce que l'écho du message affiche, et
/// ce que `Event.sendAgain` relit pour le renvoyer. Ouverte sans dossier de
/// fichiers, la base n'en gardait rien sur téléphone, et une bulle qui
/// chargeait l'image d'un écho poussait le SDK à annuler l'envoi
/// (`Event._getCachedFile`, puis `cancelSend`). Cette annulation simule une
/// rédaction, qui vide le contenu du message, celui-là même qui part : si
/// elle tombe avant le chiffrement, le média part vide (première photo d'un
/// album, le 2026-11-19).
///
/// Ce cache a d'abord vécu en mémoire. Un média en attente du réseau doit
/// pourtant retrouver son fichier après un redémarrage, sans quoi
/// `sendAgain` le supprime (`FileNoLongerInCacheException`) : il vit donc
/// dans [dossier], à côté de la base, que ni les sauvegardes d'Android ni
/// iCloud n'emportent. Le SDK efface chaque fichier une fois le message
/// parti ; les médias reçus ne sont toujours pas gardés.
class BaseRempart extends MatrixSdkDatabase with EcrituresSuivies {
  BaseRempart(super.name, {required this.dossier, super.database})
      : super.buildWithoutOpen();

  final Directory dossier;

  /// Le fichier d'un envoi : `file`, `thumbnail` (ceux du SDK) ou `fichier`
  /// (un document envoyé en flux, voir `MatrixService`).
  File fichierEnvoi(String sorte, String txid) => File(
        '${dossier.path}/${sorte}_'
        '${txid.replaceAll(RegExp('[^A-Za-z0-9._-]'), '_')}',
      );

  File _fichier(Uri uri) => fichierEnvoi(uri.host, uri.pathSegments.join());

  @override
  Future<void> storeFile(Uri mxcUri, Uint8List bytes, int time) async {
    if (mxcUri.scheme != 'cache') return super.storeFile(mxcUri, bytes, time);
    await dossier.create(recursive: true);
    await _fichier(mxcUri).writeAsBytes(bytes, flush: true);
  }

  @override
  Future<Uint8List?> getFile(Uri mxcUri) async {
    if (mxcUri.scheme != 'cache') return super.getFile(mxcUri);
    final fichier = _fichier(mxcUri);
    return await fichier.exists() ? fichier.readAsBytes() : null;
  }

  @override
  Future<bool> deleteFile(Uri mxcUri) async {
    if (mxcUri.scheme != 'cache') return super.deleteFile(mxcUri);
    final fichier = _fichier(mxcUri);
    if (!await fichier.exists()) return false;
    await fichier.delete();
    return true;
  }

  /// Efface les fichiers des envois qui ne sont plus en attente : un message
  /// supprimé avant d'être parti (`cancelSend`) laisse le sien derrière lui.
  Future<void> garderSeulement(Set<String> transactions) async {
    if (!await dossier.exists()) return;
    final gardes = {
      for (final txid in transactions)
        for (final sorte in const ['file', 'thumbnail', 'fichier'])
          fichierEnvoi(sorte, txid).path,
    };
    await for (final entree in dossier.list()) {
      if (entree is File && !gardes.contains(entree.path)) {
        await entree.delete();
      }
    }
  }
}
