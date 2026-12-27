import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart' show Client, EventTypes, UserId;
import 'package:rempart_app/data/services/changer_de_cle.dart';

/// Le coffre réduit à qui chiffre quoi : la clé par défaut doit ouvrir tous les
/// secrets à chaque instant, sans quoi les anciens messages ne se lisent plus
/// sur un nouvel appareil (REMPART-102).
class _Coffre implements SSSS {
  final gestes = <String>[];

  /// Retient la première copie, comme un réseau coupé que le SDK retente.
  Completer<void>? retenue;
  String defaut = 'vieux';
  bool copiePartielle = false;
  bool retraitCoupe = false;

  /// La bascule lève (délai, réseau) ; [prise] dit si le serveur l'a reçue.
  bool bascule = true;
  bool prise = true;

  @override
  Client get client => _Client(this);

  final secrets = <String, Set<String>>{
    for (final type in [
      EventTypes.CrossSigningMasterKey,
      EventTypes.CrossSigningSelfSigning,
      EventTypes.CrossSigningUserSigning,
      EventTypes.MegolmBackup,
    ])
      type: {'vieux'},
  };

  bool get toutSOuvreParDefaut =>
      secrets.values.every((cles) => cles.contains(defaut));

  @override
  String? get defaultKeyId => defaut;

  @override
  OpenSSSS open([String? identifier]) => _Cle(this, identifier ?? defaut);

  @override
  Map<String, Set<String>> analyzeEncryptedSecrets() =>
      {for (final e in secrets.entries) e.key: {...e.value}};

  @override
  Future<OpenSSSS> createKey([String? passphrase, String? name]) async =>
      _Cle(this, 'neuf');

  @override
  Future<Set<String>> migrateSecretsToKey({
    required OpenSSSS primaryUnlockedKey,
    required OpenSSSS destinationKey,
    String? unlockCredential,
    Map<String, OpenSSSS>? candidateOldKeys,
    bool stripKeys = false,
    bool stripAsDefaultKey = true,
  }) async {
    expect(stripKeys, isFalse, reason: 'rien ne se retire avant la bascule');
    gestes.add('copier');
    final attente = retenue;
    retenue = null;
    await attente?.future;
    for (final e in secrets.entries) {
      if (copiePartielle && e.key == EventTypes.MegolmBackup) continue;
      e.value.add(destinationKey.keyId);
    }
    return {};
  }

  @override
  Future<void> setDefaultKeyId(String keyId) async {
    gestes.add('basculer');
    if (prise) defaut = keyId;
    if (!bascule) throw TimeoutException('synchro trop lente');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements Client {
  _Client(this.coffre);

  final _Coffre coffre;

  @override
  UserId? get userID => UserId('@moi:rempart.test');

  @override
  Future<Map<String, Object?>> getAccountData(UserId userId, String type) async =>
      {'key': coffre.defaut};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Cle implements OpenSSSS {
  _Cle(this.coffre, this.keyId);

  final _Coffre coffre;

  @override
  final String keyId;

  @override
  Future<void> unlock({
    String? passphrase,
    String? recoveryKey,
    String? keyOrPassphrase,
    bool postUnlock = true,
  }) async {}

  @override
  Future<String> getStored(String type) async {
    if (!coffre.secrets[type]!.contains(keyId)) throw Exception('absent');
    return 'secret';
  }

  @override
  Future<void> validateAndStripOtherKeys(
    String type,
    String secret, {
    bool isDefaultKey = true,
  }) async {
    if (coffre.retraitCoupe) throw Exception('coupé');
    coffre.gestes.add('retirer');
    coffre.secrets[type]!.removeWhere((cle) => cle != keyId);
    expect(coffre.toutSOuvreParDefaut, isTrue);
  }

  @override
  Future<void> maybeCacheAll() async {}

  @override
  String? get recoveryKey => 'cle $keyId';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _delai = Duration(seconds: 90);

Future<String> _changer(_Coffre coffre) =>
    changerDeCle(coffre, 'phrase', 'phrase', _delai);

void main() {
  test('les secrets sont copiés avant la bascule, retirés après', () async {
    final coffre = _Coffre();

    expect(await _changer(coffre), 'cle neuf');
    expect(coffre.gestes, ['copier', 'basculer', ...List.filled(4, 'retirer')]);
    expect(coffre.toutSOuvreParDefaut, isTrue);
  });

  test('un secret non copié : la clé ne change pas', () async {
    final coffre = _Coffre()..copiePartielle = true;

    await expectLater(_changer(coffre), throwsException);
    expect(coffre.defaut, 'vieux');
    expect(coffre.toutSOuvreParDefaut, isTrue);
  });

  test('bascule en erreur mais prise par le serveur : la clé est rendue',
      () async {
    final coffre = _Coffre()..bascule = false;

    expect(await _changer(coffre), 'cle neuf');
  });

  test('bascule en erreur et non prise : aucune clé', () async {
    final coffre = _Coffre()
      ..bascule = false
      ..prise = false;

    await expectLater(_changer(coffre), throwsA(isA<TimeoutException>()));
  });

  test('prévient avant de basculer, jamais quand la copie échoue', () async {
    final coffre = _Coffre();
    Future<void> prevenir() async => coffre.gestes.add('prévenir');
    await changerDeCle(coffre, 'a', 'a', _delai, avantBascule: prevenir);
    expect(coffre.gestes.indexOf('prévenir'),
        coffre.gestes.indexOf('basculer') - 1,);

    final rate = _Coffre()..copiePartielle = true;
    await expectLater(
      changerDeCle(rate, 'a', 'a', _delai, avantBascule: prevenir),
      throwsException,
    );
    expect(rate.gestes, isNot(contains('prévenir')));
  });

  test('une copie abandonnée finit avant que la suivante commence', () async {
    final retenue = Completer<void>();
    final coffre = _Coffre()..retenue = retenue;

    await expectLater(
      changerDeCle(coffre, 'a', 'a', const Duration(milliseconds: 20)),
      throwsA(isA<TimeoutException>()),
    );
    final suivante = changerDeCle(coffre, 'a', 'a', _delai);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(coffre.gestes, ['copier']);

    retenue.complete();
    expect(await suivante, 'cle neuf');
    expect(coffre.gestes.take(3), ['copier', 'copier', 'basculer']);
  });

  test('coupé au retrait : la nouvelle clé est quand même rendue', () async {
    final coffre = _Coffre()..retraitCoupe = true;

    expect(await _changer(coffre), 'cle neuf');
    expect(coffre.defaut, 'neuf');
    expect(coffre.toutSOuvreParDefaut, isTrue);
  });
}
