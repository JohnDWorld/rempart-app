import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/presence_isolate.dart';

/// Un push arrivé application vivante mais gelée par Android se taisait : il
/// confiait le message à l'application, qui ne synchronisait plus, et rendait
/// aussitôt la main, laissant Android regeler le processus. Vu le 2026-12-05,
/// une journée entière sans notification. L'isolate du push attend donc que
/// l'application ait fini, ce qui garde le processus éveillé.
void main() {
  tearDown(() {
    PresenceIsolate.retirer();
    PresenceIsolate.surMessage = null;
  });

  test('sans application, personne ne répond', () async {
    expect(await PresenceIsolate.demander({'action': 'push'}), isNull);
  });

  test("la réponse n'arrive qu'une fois le travail fini", () async {
    final fini = Completer<void>();
    var termine = false;
    PresenceIsolate.surMessage = (message) async {
      await fini.future;
      termine = true;
    };
    PresenceIsolate.annoncer();

    final reponse = PresenceIsolate.demander({'action': 'push'});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(termine, isFalse);
    fini.complete();
    expect(await reponse, isTrue);
    expect(termine, isTrue);
  });

  test('une application muette ou en échec ne vaut pas un traitement',
      () async {
    PresenceIsolate.surMessage = (message) => Completer<void>().future;
    PresenceIsolate.annoncer();
    expect(
      await PresenceIsolate.demander(
        {'action': 'push'},
        delai: const Duration(milliseconds: 100),
      ),
      isFalse,
    );

    PresenceIsolate.surMessage = (message) async => throw StateError('base');
    expect(await PresenceIsolate.demander({'action': 'push'}), isFalse);
  });

  test("vivante mais pas encore branchée : rien n'est traité", () async {
    PresenceIsolate.annoncer();
    expect(await PresenceIsolate.demander({'action': 'push'}), isFalse);
  });
}
