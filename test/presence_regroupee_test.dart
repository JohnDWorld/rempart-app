import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/statut_presence.dart';

class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Le serveur vu par la présence : il note chaque envoi, et peut en refuser
/// un comme Synapse au-delà d'une présence toutes les 10 secondes.
class _ClientFactice extends Client {
  _ClientFactice() : super('test', database: _BaseFactice());

  final envois = <PresenceType>[];
  int refus = 0;

  @override
  bool isLogged() => true;

  @override
  UserId? get userID => UserId('@moi:rempart.test');

  @override
  Future<void> setPresence(
    UserId userId,
    PresenceType presence, {
    String? statusMsg,
  }) async {
    envois.add(presence);
    if (refus > 0) {
      refus--;
      throw MatrixException.fromJson({
        'errcode': 'M_LIMIT_EXCEEDED',
        'retry_after_ms': 7000,
      });
    }
  }
}

/// Synapse refusait plus de la moitié des présences de Rempart (REMPART-59) :
/// il n'en accepte qu'une toutes les 10 secondes par compte, et quitter
/// l'application traverse trois états d'un coup.
void main() {
  late _ClientFactice client;

  // Les états par lesquels Android fait passer l'application, un à un.
  Future<void> etats(WidgetTester tester, List<AppLifecycleState> suite) async {
    for (final e in suite) {
      tester.binding.handleAppLifecycleStateChanged(e);
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> quitter(WidgetTester tester) => etats(tester, const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);

  Future<void> revenir(WidgetTester tester) => etats(tester, const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);

  Future<void> brancher(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    client = _ClientFactice();
    final statut = StatutPresence.pourEssai()..brancher(client);
    addTearDown(statut.arreter);
    await tester.pump(const Duration(seconds: 3));
    expect(client.envois, [PresenceType.online]);
    client.envois.clear();
    // Hors de l'intervalle du premier envoi.
    await tester.pump(StatutPresence.intervalle);
  }

  testWidgets('une rafale de changements d état n envoie qu un statut',
      (tester) async {
    await brancher(tester);
    for (var i = 0; i < 3; i++) {
      await quitter(tester);
      await revenir(tester);
    }
    await quitter(tester);
    await tester.pump(const Duration(seconds: 3));

    expect(client.envois, [PresenceType.unavailable]);
  });

  testWidgets('revenu à la présence envoyée, rien ne part', (tester) async {
    await brancher(tester);
    await quitter(tester);
    await revenir(tester);
    await tester.pump(const Duration(seconds: 3));

    expect(client.envois, isEmpty);
  });

  testWidgets('deux vrais changements : 10 secondes entre les envois',
      (tester) async {
    await brancher(tester);
    await quitter(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(client.envois, [PresenceType.unavailable]);

    await revenir(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(client.envois, [PresenceType.unavailable], reason: 'trop tôt');
    await tester.pump(const Duration(seconds: 5));
    expect(client.envois, [PresenceType.unavailable, PresenceType.online]);
  });

  testWidgets('après un 429, attend le délai annoncé', (tester) async {
    await brancher(tester);
    client.refus = 1;
    await quitter(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(client.envois, [PresenceType.unavailable]);

    // Refusé vers 2 s, le délai annoncé est de 7 s.
    await tester.pump(const Duration(seconds: 5));
    expect(client.envois, hasLength(1), reason: 'avant le délai');
    await tester.pump(const Duration(seconds: 2));
    expect(client.envois, [PresenceType.unavailable, PresenceType.unavailable]);
  });
}
