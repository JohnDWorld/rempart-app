import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'banc_conversation.dart';

class _Salon extends SalonFactice {
  _Salon(super.client);

  final lus = <String>[];
  VoidCallback? _miseAJour;

  /// Un message arrive par la synchronisation.
  void recevoir(Event message) {
    messages.insert(0, message);
    _miseAJour!();
  }

  @override
  Future<void> setReadMarker(
    EventId? eventId, {
    String? mRead,
    bool? public,
  }) async =>
      lus.add(mRead!);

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
    _miseAJour = onUpdate;
    return super.getTimeline();
  }
}

void main() {
  testWidgets('un message arrivé pendant qu’on relit n’est pas marqué lu',
      (tester) async {
    final client = clientFactice();
    final salon = _Salon(client);
    const autre = '@autre:rempart.test';
    for (var i = 40; i > 0; i--) {
      salon.messages.add(
        salon.message('ancien $i', auteur: autre, id: '\$a$i'),
      );
    }
    await ouvrirConversation(
      tester,
      service: ServiceFactice(client),
      salon: salon,
    );
    await tester.pumpAndSettle();
    expect(salon.lus, [r'$a40']);

    // On remonte relire.
    await tester.drag(find.text('ancien 40'), const Offset(0, 500));
    await tester.pumpAndSettle();
    salon.recevoir(salon.message('nouveau', auteur: autre, id: r'$neuf'));
    await tester.pumpAndSettle();

    // Il attend sous le bouton « dernier message » : personne ne l'a vu, et
    // son auteur ne doit pas lire « Lu ».
    expect(salon.lus, [r'$a40']);

    await tester.tap(find.byTooltip('Aller au dernier message'));
    await tester.pumpAndSettle();
    expect(salon.lus, [r'$a40', r'$neuf']);
  });
}
