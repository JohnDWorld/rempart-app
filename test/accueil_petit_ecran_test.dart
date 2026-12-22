import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rempart_app/app/theme.dart';
import 'package:rempart_app/core/utils/regles_mot_de_passe.dart';
import 'package:rempart_app/presentation/screens/auth/login_screen.dart';
import 'package:rempart_app/presentation/screens/auth/mot_de_passe_oublie_screen.dart';
import 'package:rempart_app/presentation/screens/auth/register_screen.dart';

/// Les écrans d'accueil tiennent dans 320 points de large, le plus petit
/// téléphone courant (iPhone SE de première génération, Android d'entrée de
/// gamme). La ligne « Pas encore de compte ? Créer un compte » y débordait de
/// 7 points, bandes jaunes à l'appui (REMPART-53).
///
/// Avec la vraie police : celle des tests, plus large, ne dit rien de ce que
/// voit l'utilisateur.
void main() {
  setUpAll(() async {
    dotenv.loadFromString(envString: 'IS_LOCAL=false');
    final inter = FontLoader('Inter');
    for (final graisse in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      final octets = File('assets/fonts/Inter-$graisse.ttf').readAsBytesSync();
      inter.addFont(Future.value(ByteData.sublistView(octets)));
    }
    await inter.load();
  });

  final ecrans = <String, Widget>{
    'connexion': const LoginScreen(),
    'inscription': const RegisterScreen(),
    'mot de passe oublié': const MotDePasseOublieScreen(),
  };

  // 1,3 : le texte agrandi des réglages d'accessibilité, courant justement
  // sur les petits téléphones.
  for (final echelle in [1.0, 1.3]) {
  for (final MapEntry(key: nom, value: ecran) in ecrans.entries) {
    testWidgets('$nom : rien ne déborde à 320 points, texte à $echelle',
        (tester) async {
      tester.view
        ..physicalSize = const Size(320, 640)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = echelle;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(theme: RempartTheme.light, home: ecran),
        ),
      );
      await tester.pump();

      final erreur = tester.takeException();
      expect(erreur, isNull, reason: erreur is FlutterError ? erreur.toStringDeep() : null);
    });
  }
  }

  testWidgets('inscription : la règle du mot de passe se lit en entier',
      (tester) async {
    tester.view
      ..physicalSize = const Size(320, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: RempartTheme.light,
          home: const RegisterScreen(),
        ),
      ),
    );

    for (final aide in [
      consigneMotDePasse,
      "Unique : c'est par lui qu'on vous trouve",
    ]) {
      final texte = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(aide), matching: find.byType(RichText)),
      );
      expect(texte.didExceedMaxLines, isFalse, reason: aide);
    }
  });
}
