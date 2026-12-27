import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/brouillons.dart';
import 'package:rempart_app/data/services/client_rempart.dart';
import 'package:rempart_app/presentation/widgets/chat/message_input.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'banc_conversation.dart';

const _texte = 'écrit pendant la coupure';

class _Service extends ServiceFactice {
  _Service(super.client);

  @override
  Future<void> setTyping(String roomId, {required bool isTyping}) =>
      Future.value();
}

/// La transaction est connue d'avance, pour poser sa bulle dans le fil.
const _txid = 'essai-1';

class _Client extends ClientRempart {
  _Client(super.clientName, {required super.database, super.reseau});

  @override
  String generateUniqueTransactionId() => _txid;
}

/// Une base dont l'écriture tombe en panne après [reussies] transactions.
/// L'erreur porte le texte, comme celle de sqflite porte ses arguments.
class _BasePanne implements DatabaseApi {
  int reussies = 0;
  int pannes = 0;

  /// Retient l'écriture le temps qu'il faut.
  Completer<void>? attente;

  @override
  Future<void> transaction(Future<void> Function() action) async {
    await attente?.future;
    if (reussies-- > 0) return;
    pannes++;
    throw Exception('écriture refusée, arguments : $_texte');
  }

  @override
  Future<User?> getUser(String userId, Room room) async => null;

  @override
  Future<CachedProfileInformation?> getUserProfile(String userId) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _BasePanne base;
  late ClientRempart client;
  late SalonFactice salon;
  late List<String> requetes;

  setUp(() {
    base = _BasePanne();
    requetes = [];
    client = _Client(
      'test',
      database: base,
      reseau: MockClient((requete) async {
        requetes.add(requete.method);
        return http.Response(r'{"event_id":"$parti"}', 200);
      }),
    )
      ..userID = UserId('@moi:rempart.test')
      ..homeserver = Uri.parse('http://rempart.test')
      ..accessToken = 'jeton';
    salon = SalonFactice(client);
    Brouillons.instance.effacer(salon.id);
  });

  TextEditingController barre(WidgetTester tester) =>
      tester.widget<MessageInput>(find.byType(MessageInput)).controleur!;

  Future<void> envoyer(WidgetTester tester) async {
    await ouvrirConversation(
      tester,
      service: _Service(client),
      salon: salon,
    );
    await tester.enterText(find.byType(TextField), _texte);
    // Le bouton d'envoi remplace le micro en s'animant.
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Envoyer'));
    await tester.pump();
  }

  /// Le temps que le bandeau, le brouillon et les minuteries passent.
  Future<void> finir(WidgetTester tester) =>
      tester.pumpAndSettle(const Duration(seconds: 5));

  testWidgets('une écriture en panne le dit et rend le texte', (tester) async {
    final rapports = <String>[];
    await Sentry.init((options) {
      options
        ..dsn = 'https://cle@localhost/1'
        ..beforeSend = (evenement, _) {
          rapports.add(jsonEncode(evenement.toJson()));
          return null;
        };
    });
    addTearDown(Sentry.close);
    final bullesRetirees = <String>[];
    client.onCancelSendEvent.stream.listen(bullesRetirees.add);

    await envoyer(tester);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Message non envoyé'), findsOneWidget);
    expect(barre(tester).text, _texte);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Envoyer'), findsOneWidget);
    expect(Brouillons.instance.pour(salon.id)?.texte, _texte);
    expect(requetes, isEmpty);
    // Le SDK ne le renverra pas derrière le texte rendu.
    expect(client.annules, [_txid]);
    expect(bullesRetirees, [_txid]);
    // Le rapport dit le type d'erreur, jamais le texte.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(rapports.single, contains('_Exception'));
    expect(rapports.single, isNot(contains(_texte)));
    await finir(tester);
  });

  testWidgets('un texte commencé entre-temps reste dans la barre',
      (tester) async {
    base.attente = Completer<void>();
    salon.messages.add(
      salon.message(_texte, id: _txid, statut: EventStatus.sending),
    );
    await envoyer(tester);
    await tester.enterText(find.byType(TextField), 'autre chose');

    base.attente!.complete();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Message non envoyé'), findsOneWidget);
    expect(barre(tester).text, 'autre chose');
    // Rien n'est abandonné : le message reste le sien, dans le fil.
    expect(client.annules, isEmpty);
    expect(find.text('Réessayer'), findsOneWidget);
    await finir(tester);
  });

  testWidgets('parti quand même, le texte ne revient pas', (tester) async {
    // L'écho passe, l'envoi réussit, l'écriture d'après tombe.
    base.reussies = 1;
    await envoyer(tester);
    // La réponse HTTP ne se lit qu'en temps réel.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(seconds: 1));

    expect(requetes, ['PUT']);
    expect(base.pannes, 1);
    expect(barre(tester).text, isEmpty);
    expect(find.text('Message non envoyé'), findsNothing);
    await finir(tester);
  });
}
