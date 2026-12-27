import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/actions_notification.dart';

class _Base implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Un client d'arrière-plan dont l'ouverture prend [ouverture].
class _Client extends Client {
  _Client(this.ouverture) : super('test', database: _Base());

  final Duration ouverture;
  bool aCherche = false;

  @override
  bool isLogged() => true;

  @override
  Future<void> init({
    String? newToken,
    DateTime? newTokenExpiresAt,
    String? newRefreshToken,
    Uri? newHomeserver,
    UserId? newUserID,
    String? newDeviceName,
    String? newDeviceID,
    String? newOlmAccount,
    bool waitForFirstSync = true,
    bool waitUntilLoadCompletedLoaded = true,
    String? newOidcClientId,
    void Function(InitState)? onInitStateChanged,
    void Function()? onMigration,
  }) =>
      Future<void>.delayed(ouverture);

  /// La première chose que fait la réponse : chercher le salon.
  @override
  Room? getRoomById(RoomId roomId) {
    aCherche = true;
    return null;
  }

  @override
  Future<void> dispose({bool closeDatabase = true}) async {}
}

/// L'appelant annonce « Réponse non envoyée » au bout de 35 s, mais le travail
/// continuait derrière : la réponse pouvait partir ensuite, en double de celle
/// que l'on venait de retaper (REMPART-95).
void main() {
  Future<bool> repondre(_Client client) => executerActionSansApplication(
        action: actionRepondre,
        roomId: '!salon:rempart.test',
        texte: "J'arrive",
        ouvrir: () async => client,
      );

  testWidgets('ouverture trop lente : rien ne part', (tester) async {
    final client = _Client(const Duration(seconds: 20));
    final resultat = repondre(client);
    await tester.pump(const Duration(seconds: 21));
    expect(await resultat, isFalse);
    expect(client.aCherche, isFalse);
  });

  testWidgets('ouverture ordinaire : la réponse part', (tester) async {
    final client = _Client(const Duration(seconds: 3));
    final resultat = repondre(client);
    await tester.pump(const Duration(seconds: 4));
    await resultat;
    expect(client.aCherche, isTrue);
  });
}
