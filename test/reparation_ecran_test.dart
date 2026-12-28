import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/reparation_fil.dart';

import 'banc_conversation.dart';

class _Salon extends SalonFactice {
  _Salon(super.client);

  int ouvertures = 0;

  @override
  Future<Timeline> getTimeline({
    void Function(int index)? onChange,
    void Function(int index)? onRemove,
    void Function(int insertID)? onInsert,
    void Function()? onNewEvent,
    void Function()? onUpdate,
    String? eventContextId,
    int? limit = 300,
  }) {
    ouvertures++;
    return super.getTimeline();
  }
}

/// REMPART-115 : tant qu'un salon n'est pas réparé, l'écran ne laisse pas
/// croire son fil complet.
void main() {
  testWidgets('un salon pas encore réparé le dit, puis son fil complété est relu',
      (tester) async {
    final client = clientFactice();
    final salon = _Salon(client);
    final reparation = ReparationFil(client);
    reparation.restants.value = {salon.id};
    await ouvrirConversation(
      tester,
      service: ServiceFactice(client)..reparationFil = reparation,
      salon: salon,
    );
    await tester.pumpAndSettle();
    final note = find.textContaining('Des messages peuvent manquer');
    expect(note, findsOneWidget);
    expect(salon.ouvertures, 1);

    reparation.completes.add(salon.id);
    reparation.restants.value = const {};
    await tester.pumpAndSettle();
    expect(note, findsNothing);
    expect(salon.ouvertures, 2);
  });
}
