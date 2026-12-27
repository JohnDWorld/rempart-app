import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/brouillons.dart';
import 'package:rempart_app/data/services/client_rempart.dart';
import 'package:rempart_app/presentation/widgets/chat/message_input.dart';

import 'banc_conversation.dart';
import 'banc_stockage.dart';

const _texte = 'écrit pendant la coupure';
const _alerte = 'Envoi bloqué sur cet appareil, ce message peut encore partir.';

class _Service extends ServiceFactice {
  _Service(super.client);

  @override
  Future<void> setTyping(String roomId, {required bool isTyping}) =>
      Future.value();
}

/// Ce que le serveur fait des envois ; le refus ne vaut que pour le premier.
enum _Serveur { accepte, refuse, injoignable }

void main() {
  late Stockage stockage;
  late ClientRempart client;
  late SalonFactice salon;
  late List<String> envois;
  late _Serveur serveur;

  /// Juste après la réponse du serveur, la base lâche.
  var baseLacheApresReponse = false;

  /// Retient la réponse du serveur, le temps qu'un second message attende.
  Completer<void>? retenue;

  Future<void> preparer() async {
    stockage = Stockage();
    envois = [];
    serveur = _Serveur.accepte;
    baseLacheApresReponse = false;
    retenue = null;
    client = ClientRempart(
      'test',
      database: await ouvrirBase(stockage),
      reseau: MockClient((requete) async {
        if (requete.method != 'PUT') return http.Response('{}', 404);
        if (serveur == _Serveur.injoignable) {
          throw http.ClientException('réseau coupé');
        }
        envois.add(requete.url.pathSegments.last);
        await retenue?.future;
        final refuse = serveur == _Serveur.refuse;
        if (refuse) serveur = _Serveur.accepte;
        if (baseLacheApresReponse) {
          baseLacheApresReponse = false;
          stockage.pannes = 1;
        }
        return refuse
            ? http.Response('{"errcode":"M_FORBIDDEN","error":"non"}', 403)
            : http.Response(r'{"event_id":"$parti"}', 200);
      }),
    )
      ..userID = UserId('@moi:rempart.test')
      ..homeserver = Uri.parse('http://rempart.test')
      ..accessToken = 'jeton';
    salon = SalonFactice(client);
    client.rooms.add(salon);
    Brouillons.instance.effacer(salon.id);
  }

  group('la file d’envoi du salon se libère', () {
    Future<Object?> envoyer(String texte) => salon
        .sendTextEvent(texte, parseCommands: false)
        .timeout(const Duration(seconds: 2));

    /// Le second message attend déjà son tour quand le premier échoue.
    Future<void> deuxALaSuite() async {
      retenue = Completer<void>();
      baseLacheApresReponse = true;
      final premier = envoyer('un');
      final second = envoyer('deux');
      final echec = expectLater(
        premier,
        throwsA(isNot(isA<TimeoutException>())),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(envois, hasLength(1));
      retenue!.complete();
      await echec;
      await second;
      // Et la file sert encore.
      await envoyer('trois');
      expect(envois, hasLength(3));
    }

    test('quand la base lève après un envoi réussi', () async {
      await preparer();
      await deuxALaSuite();
    });

    test('quand la base lève après un refus du serveur', () async {
      await preparer();
      serveur = _Serveur.refuse;
      await deuxALaSuite();
    });
  });

  group('dans la conversation', () {
    Future<void> ecrire(WidgetTester tester) async {
      await ouvrirConversation(
        tester,
        service: _Service(client),
        salon: salon,
      );
      await tester.enterText(find.byType(TextField), _texte);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Envoyer'));
      await tester.pump();
    }

    Future<void> passer(WidgetTester tester, int secondes) async {
      for (var i = 0; i < secondes; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('une écriture figée le dit et laisse copier le texte',
        (tester) async {
      String? copie;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (appel) async {
          if (appel.method == 'Clipboard.setData') {
            copie = (appel.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      await tester.runAsync(preparer);
      stockage.gel = Completer<void>();
      await ecrire(tester);

      await passer(tester, 10);
      expect(find.text(_alerte), findsNothing);
      await passer(tester, 15);
      expect(find.text(_alerte), findsOneWidget);
      // Rien ne repart tout seul.
      expect(envois, isEmpty);
      await tester.tap(find.text('Copier'));
      await tester.pump();
      expect(copie, _texte);

      stockage.gel!.complete();
      await passer(tester, 5);
    });

    testWidgets('une coupure réseau ne déclenche rien', (tester) async {
      await tester.runAsync(preparer);
      serveur = _Serveur.injoignable;
      await ecrire(tester);

      await passer(tester, 45);
      expect(find.text(_alerte), findsNothing);
      expect(find.text('Message non envoyé'), findsNothing);

      // Le réseau revient : le message part, seul.
      serveur = _Serveur.accepte;
      await passer(tester, 5);
      expect(envois, hasLength(1));
    });

    testWidgets('un refus définitif du serveur rend le texte', (tester) async {
      await tester.runAsync(preparer);
      serveur = _Serveur.refuse;
      final bullesRetirees = <String>[];
      client.onCancelSendEvent.stream.listen(bullesRetirees.add);
      await ecrire(tester);
      await passer(tester, 2);

      expect(find.text('Message non envoyé'), findsOneWidget);
      final barre =
          tester.widget<MessageInput>(find.byType(MessageInput)).controleur!;
      expect(barre.text, _texte);
      // La bulle refusée s'en va : « Réessayer » ferait sinon un doublon.
      expect(bullesRetirees, envois);
      expect(client.annules, envois);
      await passer(tester, 5);
    });
  });
}
