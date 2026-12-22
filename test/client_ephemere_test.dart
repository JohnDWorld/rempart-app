import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/client_rempart.dart';

/// La base de l'application vue du client : elle note ce qu'on lui fait, et
/// lève à la lecture, ce qui fait échouer `init`.
class _Base implements DatabaseApi {
  final faits = <String>[];

  @override
  Future<Map<String, dynamic>?> getClient(String name) async =>
      throw StateError('lecture impossible');

  @override
  Future<void> clear() async => faits.add('clear');

  @override
  Future<void> delete() async => faits.add('delete');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Quand `init` échoue, le SDK vide la base (`clear`, raison `initFailed`),
/// et la supprime si la vidange échoue : c'est sa règle, jusqu'à la 21.0.0.
/// Pour l'application, c'est une déconnexion. Pour un client d'arrière-plan,
/// réveillé par un push sur la même base, une erreur passagère effaçait la
/// session de l'appareil et ses clés locales (REMPART-60).
void main() {
  test("le SDK vide la base quand init échoue : la règle qu'on écarte",
      () async {
    final base = _Base();
    await expectLater(
      ClientRempart('test', database: base).init(waitForFirstSync: false),
      throwsA(anything),
    );
    expect(base.faits, contains('clear'));
  });

  test("un client d'arrière-plan qui échoue laisse la base intacte", () async {
    final base = _Base();
    await expectLater(
      ClientEphemere('test', database: base).init(waitForFirstSync: false),
      throwsA(anything),
    );
    expect(base.faits, isEmpty);
  });
}
