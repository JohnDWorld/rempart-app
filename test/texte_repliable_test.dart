import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rempart_app/presentation/widgets/chat/texte_repliable.dart';

/// La transcription d'un long vocal restait affichée en entier et couvrait
/// l'écran (relevé le 2026-12-04).
void main() {
  Future<void> poser(WidgetTester t, String texte) => t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 250,
              child: TexteRepliable(
                texte,
                style: const TextStyle(fontSize: 14),
                styleLien: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        ),
      );

  testWidgets('un long texte se replie et se déplie', (t) async {
    await poser(t, 'Bon ben écoute, j’espère que tu vas bien. ' * 8);
    final replie = t.getSize(find.byType(Text).first).height;
    expect(find.text('Voir plus'), findsOneWidget);

    await t.tap(find.text('Voir plus'));
    await t.pump();
    expect(find.text('Voir moins'), findsOneWidget);
    expect(t.getSize(find.byType(Text).first).height, greaterThan(replie * 2));

    await t.tap(find.text('Voir moins'));
    await t.pump();
    expect(find.text('Voir plus'), findsOneWidget);
    expect(t.getSize(find.byType(Text).first).height, replie);
  });

  testWidgets("un texte court n'a pas de lien", (t) async {
    await poser(t, 'Salut, rappelle-moi.');
    expect(find.text('Voir plus'), findsNothing);
    expect(find.text('Voir moins'), findsNothing);
  });
}
