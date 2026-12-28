import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/presentation/widgets/chat/message_bubble.dart';

import 'banc_conversation.dart';

const _charger = 'Charger les messages plus anciens';

/// Un fil dont la suite reste à lire : chaque demande est notée, et rend ce que
/// [_Salon.suite] décide.
class _Fil extends FilFactice {
  _Fil(super.room, super.events, this.salon);

  final _Salon salon;

  @override
  bool get canRequestHistory => salon.reste;

  @override
  Future<void> requestHistory({
    int historyCount = 30,
    StateFilter? filter,
  }) async {
    salon.demandes++;
    await salon.suite?.call();
    salon.miseAJour?.call();
  }
}

class _Salon extends SalonFactice {
  _Salon(super.client);

  int demandes = 0;
  bool reste = true;
  Future<void> Function()? suite;
  VoidCallback? miseAJour;

  Event _photo(int i, DateTime quand) => Event(
        type: EventTypes.Message,
        content: {
          'msgtype': MessageTypes.Image,
          'body': 'photo$i.jpg',
          'fr.rempart.album': {'id': 'envoi'},
        },
        room: this,
        eventId: EventId('\$p$i'),
        senderId: UserId('@moi:rempart.test'),
        originServerTs: quand,
      );

  Event _texte(String texte, DateTime quand) => Event(
        type: EventTypes.Message,
        content: {'msgtype': MessageTypes.Text, 'body': texte},
        room: this,
        eventId: EventId('\$${texte.replaceAll(' ', '')}'),
        senderId: UserId('@moi:rempart.test'),
        originServerTs: quand,
      );

  /// Du plus récent au plus ancien : [recents], [album] photos parties
  /// ensemble, puis [anciens], chacun son jour.
  void remplir({int recents = 10, int album = 0, int anciens = 10}) {
    for (var i = 0; i < recents; i++) {
      messages.add(_texte('récent $i', DateTime(2026, 3, 3)));
    }
    for (var i = 0; i < album; i++) {
      messages.add(_photo(i, DateTime(2026, 3, 2)));
    }
    for (var i = 0; i < anciens; i++) {
      messages.add(_texte('ancien $i', DateTime(2026, 3)));
    }
  }

  @override
  Future<Timeline> getTimeline({
    void Function(int index)? onChange,
    void Function(int index)? onRemove,
    void Function(int insertID)? onInsert,
    void Function()? onNewEvent,
    void Function()? onUpdate,
    String? eventContextId,
    int? limit = 300,
  }) {
    miseAJour = onUpdate;
    return Future.value(_Fil(this, messages, this));
  }
}

Future<_Salon> _ouvrir(
  WidgetTester tester, {
  int recents = 10,
  int album = 0,
  int anciens = 10,
  bool reste = true,
}) async {
  final client = clientFactice();
  final salon = _Salon(client)
    ..reste = reste
    ..remplir(recents: recents, album: album, anciens: anciens);
  await ouvrirConversation(
    tester,
    service: ServiceFactice(client),
    salon: salon,
  );
  await tester.pump(const Duration(seconds: 1));
  return salon;
}

/// Un salon rejoint le 3 mars : [visibles] messages depuis, et avant lui des
/// messages que cet appareil ne saura pas lire.
Future<void> _ouvrirApresArrivee(
  WidgetTester tester, {
  required int visibles,
}) async {
  final client = clientConnecte();
  final salon = _Salon(client)
    ..reste = false
    ..remplir(recents: visibles, anciens: 0);
  Event evenement(String id, String type, Map<String, Object?> contenu,
          DateTime quand,) =>
      Event(
        type: type,
        content: contenu,
        room: salon,
        eventId: EventId(id),
        senderId: UserId('@autre:rempart.test'),
        originServerTs: quand,
        stateKey: type == EventTypes.RoomMember ? client.userID.toString() : null,
      );
  salon.messages.addAll([
    evenement(r'$arrivee', EventTypes.RoomMember, {'membership': 'join'},
        DateTime(2026, 3, 3),),
    for (var i = 0; i < 3; i++)
      evenement(
        '\$illisible$i',
        EventTypes.Encrypted,
        {'msgtype': MessageTypes.BadEncrypted, 'body': 'chiffré'},
        DateTime(2026, 3),
      ),
    evenement(r'$creation', EventTypes.RoomCreate, {}, DateTime(2026)),
  ]);
  await ouvrirConversation(
    tester,
    service: ServiceFactice(client),
    salon: salon,
  );
  await tester.pump(const Duration(seconds: 1));
}

/// Tire le fil vers le bas jusqu'au plus ancien message chargé. Sans
/// `pumpAndSettle` : un fil qui redemande sans fin ne se pose jamais.
Future<void> _remonter(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.dragFrom(const Offset(400, 250), const Offset(0, 500));
    await tester.pump(const Duration(milliseconds: 300));
  }
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('un album ne fait pas taire la demande de la suite',
      (tester) async {
    final salon = await _ouvrir(tester, album: 10);
    await _remonter(tester);
    expect(salon.demandes, greaterThan(0));
  });

  testWidgets('des pages sans rien à montrer ne tournent pas sans fin',
      (tester) async {
    final salon = await _ouvrir(tester);
    await _remonter(tester);
    expect(salon.demandes, inInclusiveRange(2, 10));
    expect(find.text(_charger), findsOneWidget);

    final avant = salon.demandes;
    await tester.tap(find.text(_charger));
    await tester.pump(const Duration(seconds: 1));
    expect(salon.demandes, greaterThan(avant));
  });

  // Après un redémarrage avec un jeton récent en base, le serveur rend des
  // pages de messages déjà connus : le jeton recule, rien ne s'ajoute.
  testWidgets('des pages déjà connues ne comptent pas dans la borne',
      (tester) async {
    final salon = await _ouvrir(tester);
    salon.suite = () async {
      // ignore: invalid_use_of_internal_member
      salon.prev_batch = 't${salon.demandes}';
      if (salon.demandes == 25) salon.reste = false;
    };
    await _remonter(tester);
    expect(salon.demandes, 25);
  });

  testWidgets('une première page sans rien à montrer demande la suite',
      (tester) async {
    final salon = await _ouvrir(tester, recents: 0, anciens: 0);
    await tester.pump(const Duration(seconds: 1));
    expect(salon.demandes, greaterThan(0));
  });

  testWidgets('une suite qui échoue se dit, et se redemande', (tester) async {
    final salon = await _ouvrir(tester);
    salon.suite = () async => throw Exception('réseau coupé');
    await _remonter(tester);
    expect(salon.demandes, 1);
    expect(find.text('Messages plus anciens non chargés'), findsOneWidget);

    salon.suite = () async => salon.reste = false;
    await tester.tap(find.text('Réessayer'));
    await tester.pump(const Duration(seconds: 1));
    expect(salon.demandes, 2);
    expect(find.text('Messages plus anciens non chargés'), findsNothing);
  });

  testWidgets('le début de la conversation se voit', (tester) async {
    final salon = await _ouvrir(tester, reste: false);
    salon.messages.add(
      Event(
        type: EventTypes.RoomCreate,
        content: {},
        room: salon,
        eventId: EventId(r'$creation'),
        senderId: UserId('@moi:rempart.test'),
        originServerTs: DateTime(2026),
      ),
    );
    await _remonter(tester);
    expect(find.text('Début de la conversation'), findsOneWidget);
  });

  testWidgets('un historique coupé avant le début se dit aussi',
      (tester) async {
    await _ouvrir(tester, reste: false);
    await _remonter(tester);
    expect(
      find.text('Les messages plus anciens ne sont pas disponibles'),
      findsOneWidget,
    );
  });

  testWidgets('un album ne décale pas les séparateurs de jour', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _ouvrir(tester, recents: 2, album: 6, anciens: 2, reste: false);
    final jours = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byWidgetPredicate(
              (w) => '${w.runtimeType}' == '_SeparateurDate',
            ),
            matching: find.byType(Text),
          ),
        )
        .map((t) => t.data)
        .toList();
    // Un séparateur par jour, ni répété ni oublié.
    expect(jours.toSet(), hasLength(3), reason: '$jours');
    expect(jours, hasLength(3), reason: '$jours');
  });

  testWidgets('le saut vers un message tient compte des albums',
      (tester) async {
    await _ouvrir(tester, album: 10, anciens: 40, reste: false);
    await tester.tap(find.byTooltip('Rechercher dans la conversation'));
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField).first, 'ancien 5');
    await tester.pump(const Duration(seconds: 1));
    Finder bulle() => find.descendant(
          of: find.byType(MessageBubble),
          matching: find.text('ancien 5'),
        );
    await tester.tap(bulle());
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(bulle(), findsOneWidget);
    // La mise en évidence s'éteint seule : la laisser finir.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('des messages tous masqués ne font pas une conversation vide',
      (tester) async {
    await _ouvrirApresArrivee(tester, visibles: 0);
    expect(find.text('Aucun message lisible'), findsOneWidget);
    expect(find.text('Envoyez le premier message !'), findsNothing);
  });

  testWidgets('le haut du fil dit les messages masqués', (tester) async {
    await _ouvrirApresArrivee(tester, visibles: 3);
    expect(
      find.text(
        'Les messages plus anciens ne sont pas lisibles sur cet appareil',
      ),
      findsOneWidget,
    );
    expect(find.text('Début de la conversation'), findsNothing);
  });
}
