import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';

import 'banc_conversation.dart';

class _Salon extends SalonFactice {
  _Salon(super.client);

  final envois = <({String texte, bool commandes})>[];

  /// L'envoi attend le réseau, comme hors ligne.
  final reseau = Completer<EventId?>();

  @override
  Future<EventId?> sendTextEvent(
    String message, {
    String? txid,
    Event? inReplyTo,
    String? editEventId,
    bool parseMarkdown = true,
    bool parseCommands = true,
    String msgtype = MessageTypes.Text,
    String? threadRootEventId,
    String? threadLastEventId,
    StringBuffer? commandStdout,
    bool addMentions = true,
    bool displayPendingEvent = true,
  }) {
    envois.add((texte: message, commandes: parseCommands));
    return reseau.future;
  }
}

void main() {
  testWidgets('modifier hors réseau, et en « /… », envoie le texte tel quel',
      (tester) async {
    final client = clientFactice();
    final salon = _Salon(client);
    salon.messages.add(salon.message('bonjour'));
    await ouvrirConversation(
      tester,
      service: ServiceFactice(client),
      salon: salon,
    );
    await tester.longPress(find.text('bonjour'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Modifier'));
    await tester.tap(find.text('Modifier'));
    await tester.pumpAndSettle();
    final champ = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(champ, '/leave');
    await tester.tap(find.text('Modifier'));
    await tester.pumpAndSettle();

    // Le dialogue restait ouvert jusqu'au retour du réseau, et un second
    // appui envoyait la modification deux fois.
    expect(find.byType(AlertDialog), findsNothing);
    // Sinon le SDK exécute la commande : « /leave » quitte le salon.
    expect(salon.envois, [(texte: '/leave', commandes: false)]);
  });
}
