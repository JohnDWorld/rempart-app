import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rempart_app/data/services/cle_a_noter.dart';
import 'package:rempart_app/presentation/widgets/common/recovery_key_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// La clé ne vit qu'en mémoire : application tuée ou déconnexion avant de
/// l'avoir montrée, et rien ne disait qu'elle manquait (REMPART-102).
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('une clé créée reste à noter, pour son compte seulement', () async {
    await CleANoter.marquer('@moi:rempart.test');

    expect(await CleANoter.pour('@moi:rempart.test'), isTrue);
    expect(await CleANoter.pour('@autre:rempart.test'), isFalse);
  });

  testWidgets("elle ne l'est plus quand on confirme l'avoir sauvegardée",
      (tester) async {
    await CleANoter.marquer('@moi:rempart.test');
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showRecoveryKeyDialog(context, 'CLE'),
            child: const Text('ouvrir'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    expect(await CleANoter.pour('@moi:rempart.test'), isTrue);

    await tester.tap(find.text("J'ai sauvegardé ma clé"));
    await tester.pumpAndSettle();

    expect(await CleANoter.pour('@moi:rempart.test'), isFalse);
  });
}
