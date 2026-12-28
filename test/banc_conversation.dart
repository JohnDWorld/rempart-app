import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/client_rempart.dart';
import 'package:rempart_app/data/services/matrix_service.dart';
import 'package:rempart_app/data/services/partage_entrant.dart';
import 'package:rempart_app/data/services/reparation_fil.dart';
import 'package:rempart_app/presentation/screens/chat/chat_screen.dart';

/// Le service Matrix réduit à ce qu'un essai redéfinit.
class ServiceFactice implements MatrixService {
  ServiceFactice(this.client);

  @override
  final Client client;

  @override
  String? get currentUserId => '@moi:rempart.test';

  @override
  Future<int?> limiteEnvoi() async => null;

  @override
  ReparationFil? reparationFil;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Base implements DatabaseApi {
  @override
  Future<User?> getUser(String userId, Room room) async => null;

  @override
  Future<CachedProfileInformation?> getUserProfile(String userId) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Le fil, réduit aux messages qu'on lui donne.
class FilFactice implements Timeline {
  FilFactice(this.room, this.events);

  @override
  final Room room;

  @override
  final List<Event> events;

  @override
  // ignore: cancel_subscriptions
  StreamSubscription<String>? sessionIdReceivedSub;

  @override
  bool get canRequestHistory => false;

  @override
  Map<EventId, Map<String, Set<Event>>> get aggregatedEvents => const {};

  @override
  Future<void> requestHistory({int historyCount = 30, StateFilter? filter}) =>
      Future.value();

  @override
  void cancelSubscriptions() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Un salon rejoint sans base ni serveur : la barre de saisie et les gestes de
/// l'écran s'essaient sur [messages], du plus récent au plus ancien.
class SalonFactice extends Room {
  SalonFactice(Client client)
      : super(id: RoomId('!salon:rempart.test'), client: client);

  final messages = <Event>[];

  /// Un message texte dans ce salon.
  Event message(
    String texte, {
    String auteur = '@moi:rempart.test',
    String id = r'$message',
    EventStatus statut = EventStatus.synced,
  }) =>
      Event(
        type: EventTypes.Message,
        content: {'msgtype': MessageTypes.Text, 'body': texte},
        room: this,
        eventId: EventId(id),
        senderId: UserId(auteur),
        originServerTs: DateTime(2026),
        status: statut,
      );

  @override
  Future<List<User>> requestParticipants([
    List<Membership> membershipFilter = const [
      Membership.join,
      Membership.invite,
      Membership.knock,
    ],
    bool suppressWarning = false,
    bool? cache,
    bool enforceFetchFromServer = false,
  ]) =>
      Future.value(const []);

  @override
  Future<void> setReadMarker(
    EventId? eventId, {
    String? mRead,
    bool? public,
  }) =>
      Future.value();

  @override
  Future<Timeline> getTimeline({
    void Function(int index)? onChange,
    void Function(int index)? onRemove,
    void Function(int insertID)? onInsert,
    void Function()? onNewEvent,
    void Function()? onUpdate,
    String? eventContextId,
    int? limit = 300,
  }) =>
      Future.value(FilFactice(this, messages));
}

ClientRempart clientFactice() => ClientRempart('test', database: _Base());

/// Un client qui sait qui il est, pour ce qui dépend de sa propre arrivée.
ClientRempart clientConnecte() => _ClientConnecte();

class _ClientConnecte extends ClientRempart {
  _ClientConnecte() : super('test', database: _Base());

  @override
  UserId get userID => UserId('@moi:rempart.test');
}

Future<void> ouvrirConversation(
  WidgetTester tester, {
  required MatrixService service,
  required Room salon,
  Partage? partage,
}) async {
  await initializeDateFormatting('fr_FR');
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        matrixServiceProvider.overrideWithValue(service),
        roomProvider.overrideWith((ref, id) => salon),
      ],
      child: MaterialApp(
        home: ChatScreen(conversationId: salon.id, partage: partage),
      ),
    ),
  );
  await tester.pump();
}
