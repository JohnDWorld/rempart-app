import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/client_rempart.dart';

class _Base implements DatabaseApi {
  final faits = <String>[];

  /// Ce qui arrive pendant la lecture que `logout` fait en premier.
  Future<void> Function()? pendantLaLecture;

  @override
  Future<Map<String, dynamic>?> getClient(String name) async {
    await pendantLaLecture?.call();
    return null;
  }

  @override
  Future<void> clear() async => faits.add('clear');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Ce que le serveur répond à la seconde question, celle qui confirme.
class _Client extends ClientRempart {
  _Client(DatabaseApi base)
      : super('test', database: base, attenteConfirmation: Duration.zero);

  Exception? erreur;

  @override
  Future<TokenOwnerInfo> getTokenOwner() async {
    final e = erreur;
    if (e != null) throw e;
    return TokenOwnerInfo(userId: UserId('@a:rempart.test'));
  }
}

MatrixException _refus({bool passager = false}) => MatrixException.fromJson({
      'errcode': 'M_UNKNOWN_TOKEN',
      'error': 'Invalid access token passed.',
      'soft_logout': passager,
    });

/// Retirer un appareil (« Appareils connectés ») fait refuser son jeton. Le SDK
/// vidait alors sa base sans que l'application le sache, et celle-ci, toujours
/// connectée à Supabase, refaisait une session au lancement suivant : l'appareil
/// retiré revenait (REMPART-95). Se déconnecter de tout demande un refus
/// confirmé.
void main() {
  late _Base base;
  late _Client client;
  late List<String> retraits;

  setUp(() {
    base = _Base();
    retraits = [];
    client = _Client(base)
      ..accessToken = 'jeton'
      ..erreur = _refus()
      ..surSessionRetiree = () => retraits.add(base.faits.join());
  });

  Future<void> refuse() =>
      client.clear(reason: SessionClearReason.unknownToken);

  test('un refus confirmé vide la base puis se signale', () async {
    await refuse();
    expect(client.sessionRetiree, isTrue);
    expect(retraits, ['clear']);
  });

  test('un jeton accepté à la seconde question ne retire rien', () async {
    client.erreur = null;
    await refuse();
    expect(base.faits, isEmpty);
    expect(client.sessionRetiree, isFalse);
  });

  test('serveur injoignable ou refus passager : on ne vide rien', () async {
    for (final erreur in [Exception('connexion coupée'), _refus(passager: true)]) {
      client.erreur = erreur;
      await refuse();
    }
    expect(base.faits, isEmpty);
    expect(retraits, isEmpty);
  });

  test("une base vidée pour une autre raison n'est pas un retrait", () async {
    await client.clear(reason: SessionClearReason.logout);
    await client.clear(reason: SessionClearReason.initFailed);
    expect(client.sessionRetiree, isFalse);
    expect(retraits, isEmpty);
  });

  test("le jeton refusé pendant notre propre déconnexion n'en est pas un",
      () async {
    base.pendantLaLecture = refuse;
    // La requête de déconnexion échoue ensuite, faute de serveur.
    await expectLater(client.logout(), throwsA(anything));
    expect(client.sessionRetiree, isFalse);
    expect(retraits, isEmpty);
  });
}
