import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'banc_conversation.dart';

void main() {
  testWidgets('la loupe donne le curseur au champ, même si elle a le focus',
      (tester) async {
    final client = clientFactice();
    await ouvrirConversation(
      tester,
      service: ServiceFactice(client),
      salon: SalonFactice(client),
    );
    await tester.pumpAndSettle();

    // Sur le web avec l'accessibilité, le navigateur donne le focus au bouton
    // touché. Flutter le réutilise ensuite pour « Fermer la recherche ».
    Focus.of(tester.element(find.byIcon(Icons.search))).requestFocus();
    await tester.pump();
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();

    final champ = find.descendant(
      of: find.widgetWithText(TextField, 'Rechercher dans la conversation'),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(champ).focusNode.hasFocus, isTrue);
  });
}
