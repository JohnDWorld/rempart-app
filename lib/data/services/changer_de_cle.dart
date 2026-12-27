import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart';

/// La copie en cours. Abandonnée au délai, elle continue, et le SDK écrit
/// chaque secret en entier : la suivante attend qu'elle ait fini.
Future<void> _derniereCopie = Future.value();

/// Change la clé par défaut du coffre sans jamais le laisser à moitié, et rend
/// la nouvelle clé de récupération.
///
/// Le SDK (`Bootstrap`) retire l'ancien chiffrement des secrets AVANT de changer
/// de clé par défaut : coupé entre les deux, le coffre s'ouvrait encore mais
/// plus la sauvegarde, et les anciens messages étaient illisibles sur un nouvel
/// appareil (REMPART-102). Ici les secrets sont copiés, puis la clé par défaut
/// change, puis les anciennes sont retirées : à chaque instant la clé par
/// défaut ouvre tout.
///
/// [ouverture] ouvre le coffre en place, [cible] est la phrase de la clé neuve.
/// [avantBascule] est appelé quand la clé va changer. [delai] borne la copie
/// seule : une copie abandonnée ne bascule jamais. La bascule, elle, a pu être
/// prise par le serveur même en erreur, et la clé est alors rendue, sans quoi
/// personne ne la verrait jamais.
Future<String> changerDeCle(
  SSSS ssss,
  String ouverture,
  String cible,
  Duration delai, {
  Future<void> Function()? avantBascule,
}) async {
  // Coupé, le SDK retente sans fin : d'où la borne.
  final copie = _derniereCopie.then((_) => _copier(ssss, ouverture, cible));
  _derniereCopie = copie.then((_) {}, onError: (_) {});
  final neuve = await copie.timeout(delai);
  await avantBascule?.call();
  try {
    await ssss.setDefaultKeyId(neuve.keyId);
  } catch (e) {
    // Serveur injoignable : cette lecture lève aussi, et l'on ne montre rien
    // d'une clé qui n'ouvre peut-être rien.
    final defaut = await ssss.client.getAccountData(
      ssss.client.userID!,
      EventTypes.SecretStorageDefaultKey,
    );
    if (defaut['key'] != neuve.keyId) rethrow;
  }

  // La clé est neuve : retirer les anciennes ne doit plus rien faire échouer.
  try {
    for (final secret in ssss.analyzeEncryptedSecrets().entries) {
      if (!secret.value.contains(neuve.keyId)) continue;
      await neuve.validateAndStripOtherKeys(
        secret.key,
        await neuve.getStored(secret.key),
      );
    }
    await neuve.maybeCacheAll();
  } catch (e) {
    debugPrint('Coffre : anciennes clés non retirées: $e');
  }
  return neuve.recoveryKey!;
}

/// Une clé neuve qui ouvre tous les secrets, sans toucher à la clé par défaut.
Future<OpenSSSS> _copier(SSSS ssss, String ouverture, String cible) async {
  final ancienne = ssss.open();
  await ancienne.unlock(keyOrPassphrase: ouverture, postUnlock: false);
  final presents = ssss.analyzeEncryptedSecrets();

  // Des secrets restés sous une autre clé (changement interrompu) : on l'ouvre
  // aussi, pour les reprendre.
  final autres = <String, OpenSSSS>{};
  for (final id in presents.values.expand((ids) => ids).toSet()) {
    if (id == ancienne.keyId) continue;
    for (final essai in [ouverture, cible]) {
      try {
        final cle = ssss.open(id);
        await cle.unlock(keyOrPassphrase: essai, postUnlock: false);
        autres[id] = cle;
        break;
      } catch (_) {}
    }
  }

  final neuve = await ssss.createKey(cible);
  await ssss.migrateSecretsToKey(
    primaryUnlockedKey: ancienne,
    destinationKey: neuve,
    candidateOldKeys: autres,
  );
  // Le SDK tait un secret qu'il n'a pas pu copier : on les relit, et on ne
  // change de clé que s'ils y sont tous.
  for (final type in [
    EventTypes.CrossSigningMasterKey,
    EventTypes.CrossSigningSelfSigning,
    EventTypes.CrossSigningUserSigning,
    EventTypes.MegolmBackup,
  ]) {
    if (presents.containsKey(type)) await neuve.getStored(type);
  }
  return neuve;
}
