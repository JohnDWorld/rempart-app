import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rempart_app/data/models/user_bot.dart';
import 'package:rempart_app/presentation/widgets/bots/configuration_bot.dart';

/// Un bot dit à quoi il sert : « Configurer » refuse une description vide
/// (le serveur la refuse aussi, en 400), et un ancien bot qui n'en a pas la
/// demande dès l'ouverture.
void main() {
  Future<void> ouvrir(WidgetTester tester, UserBot bot) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => configurerBot(context, ref, bot),
              child: const Text('ouvrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
  }

  bool enregistrerActif(WidgetTester tester) {
    final bouton = find.ancestor(
      of: find.text('Enregistrer'),
      matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
    );
    return tester.widget<ButtonStyleButton>(bouton.first).onPressed != null;
  }

  const message = 'Obligatoire : à quoi sert ce bot, en une phrase.';

  testWidgets('un bot sans description la demande', (tester) async {
    await ouvrir(tester, const UserBot(botId: 'b', mxid: '@a:s', name: 'A'));
    expect(find.text(message), findsOneWidget);
    expect(enregistrerActif(tester), isFalse);

    await tester.enterText(find.widgetWithText(TextField, 'Description'), 'Fait la météo');
    await tester.pump();
    expect(find.text(message), findsNothing);
    expect(enregistrerActif(tester), isTrue);
  });

  testWidgets('vider la description bloque « Enregistrer »', (tester) async {
    await ouvrir(
      tester,
      const UserBot(botId: 'b', mxid: '@a:s', name: 'A', description: 'Fait la météo'),
    );
    expect(enregistrerActif(tester), isTrue);

    await tester.enterText(find.widgetWithText(TextField, 'Description'), '   ');
    await tester.pump();
    expect(find.text(message), findsOneWidget);
    expect(enregistrerActif(tester), isFalse);
  });
}
