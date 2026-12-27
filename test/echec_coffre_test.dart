import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/presentation/screens/auth/reinitialiser_mot_de_passe_screen.dart';

void main() {
  test('une coupure réseau n’accuse pas la clé de récupération', () {
    for (final coupure in [
      const SocketException('hors ligne'),
      TimeoutException('trop long'),
    ]) {
      final message = messageEchecCoffre(coupure, sansCle: false);
      // « Cette clé n'ouvre pas » poussait à cocher « je n'ai plus ma clé »,
      // ce qui efface l'historique.
      expect(message, isNot(contains("n'ouvre pas")));
      expect(message, contains('réseau'));
    }
    expect(
      messageEchecCoffre(Exception('mauvaise clé'), sansCle: false),
      contains("n'ouvre pas"),
    );
  });
}
