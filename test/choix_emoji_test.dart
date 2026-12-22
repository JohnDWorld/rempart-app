import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as mui;
import 'package:rempart_app/app/theme.dart';
import 'package:rempart_app/data/providers/emoji_jaime.dart';
import 'package:rempart_app/presentation/widgets/chat/choix_emoji.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Tous les emojis en réaction et en j'aime, comme sur WhatsApp ou Signal.
/// Avant le 2026-11-27, six symboles fixes en réaction et huit pour le
/// j'aime.
void main() {
  test('les emojis que la police dessine en noir ne sont pas proposés', () {
    for (final noir in ['↩️', '⬆️', '1️⃣', '#️⃣', '©️', '™️', '‼️', '▶️']) {
      expect(dessineEnNoir(noir), isTrue, reason: noir);
    }
    for (final couleur in ['👍', '👍🏽', '❤️', '💙', '⚡', '➡️', '✅', '❌']) {
      expect(dessineEnNoir(couleur), isFalse, reason: couleur);
    }
    final proposes = {
      for (final categorie in jeuEmojis(const Locale('fr')))
        for (final e in categorie.emoji) e.emoji.trim(),
    };
    expect(proposes, containsAll(['💙', '⚡', '👍', '😂']));
    expect(proposes, isNot(contains('↩️')));
  });

  test('la recherche trouve par un mot seul, avec ou sans accent', () {
    final cles = motsCles('amour | cœur | cœur bleu | sentiment').split(' | ');
    expect(cles, containsAll(['bleu', 'coeur', 'cœur', 'coeur bleu']));
    final eclair = motsCles('courant | éclair | haute tension').split(' | ');
    expect(eclair, containsAll(['eclair', 'éclair', 'haute', 'tension']));
    final bleus = [
      for (final categorie in jeuEmojis(const Locale('fr')))
        for (final e in categorie.emoji)
          if (e.keywords.any((k) => k.startsWith('bleu'))) e.emoji,
    ];
    expect(bleus, contains('💙'));
  });

  test("le j'aime prend tout emoji sauf ❌, déjà le pouce en bas", () {
    expect(emojiJaimeAccepte('💙'), isTrue);
    expect(emojiJaimeAccepte('⚡'), isTrue);
    expect(emojiJaimeAccepte('❌'), isFalse);
    expect(emojiJaimeAccepte(' '), isFalse);
    expect(emojiJaimeAccepte(null), isFalse);
  });

  testWidgets("rend l'emoji touché", (t) async {
    SharedPreferences.setMockInitialValues({});
    String? choisi;
    await t.pumpWidget(
      MaterialApp(
        theme: RempartTheme.light,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ChoixEmoji(onChoisi: (emoji) => choisi = emoji),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Aucun emoji récent'), findsOneWidget);

    await t.tap(find.byIcon(Icons.tag_faces));
    await t.pumpAndSettle();
    await t.tap(find.text('😂'));
    expect(choisi, '😂');
  });

  // Le sélecteur 5 dessine avec material_ui, qui ne lit ni les localisations
  // ni le thème de flutter/material : sans le pont, ses onglets levaient et sa
  // recherche prenait le thème clair en sombre (REMPART-61).
  testWidgets('le sélecteur et sa recherche suivent le thème sombre de Rempart', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.pumpWidget(
      MaterialApp(
        theme: RempartTheme.dark,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ChoixEmoji(onChoisi: (_) {}),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final dedans = t.element(find.byType(mui.TabBar));
    final theme = mui.Theme.of(dedans);
    expect(theme.brightness, Brightness.dark);
    expect(theme.colorScheme.primary, RempartTheme.dark.colorScheme.primary);
    expect(mui.MaterialLocalizations.of(dedans), isNotNull);

    await t.tap(find.byIcon(Icons.search));
    await t.pumpAndSettle();
    await t.enterText(find.byType(EditableText), 'coeur');
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
