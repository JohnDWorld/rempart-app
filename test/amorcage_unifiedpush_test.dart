import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/presence_isolate.dart';
import 'package:rempart_app/main.dart';

/// Réveillé par UnifiedPush, le processus s'annonçait comme l'application :
/// l'isolate du push lui demandait alors de traiter le message, se répondait
/// « non » faute d'application, et affichait l'avis neutre à chaque
/// notification (REMPART-59).
void main() {
  tearDown(PresenceIsolate.retirer);

  test("le réveil d'UnifiedPush n'annonce rien", () async {
    var reveille = false;
    final suite = await amorcer(
      ['--unifiedpush-bg'],
      reveil: () async => reveille = true,
    );
    expect(suite, isFalse);
    expect(reveille, isTrue);
    expect(PresenceIsolate.applicationVivante, isFalse);
  });

  test("l'application s'annonce", () async {
    final suite = await amorcer([], reveil: () async => fail('pas de réveil'));
    expect(suite, isTrue);
    expect(PresenceIsolate.applicationVivante, isTrue);
  });
}
