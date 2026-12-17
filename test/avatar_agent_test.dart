import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/client_rempart.dart';
import 'package:rempart_app/presentation/widgets/chat/message_bubble.dart';
import 'package:rempart_app/presentation/widgets/common/user_avatar.dart';

/// Base factice : le moindre accès lèverait, ce qui prouve qu'il n'y en a pas.
class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _agent = '@heimdall:rempart.test';
const _personne = '@lea:rempart.test';

void main() {
  final client = ClientRempart('test', database: _BaseFactice());

  /// Un tête-à-tête avec [contact], ou un groupe sans lui.
  Room salon({String? contact}) => Room(
    id: RoomId('!salon:rempart.test'),
    client: client,
    summary: RoomSummary.fromJson({
      'm.heroes': contact == null ? [_agent, _personne] : [contact],
    }),
  );

  Future<UserAvatar> avatarDe(
    WidgetTester t,
    String expediteur,
    Room room,
  ) async {
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          // Seul l'agent a un kit d'images.
          kitAvatarProvider.overrideWith(
            (ref, mxid) async =>
                mxid == _agent ? {'neutre': Uri.parse('mxc://x/neutre')} : null,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MessageBubble(
              event: Event(
                type: EventTypes.Message,
                content: {'msgtype': MessageTypes.Text, 'body': 'Bonjour'},
                room: room,
                eventId: EventId(r'$1'),
                senderId: UserId(expediteur),
                originServerTs: DateTime(2026, 12, 16, 12),
              ),
              isMine: false,
              showAvatar: true,
            ),
          ),
        ),
      ),
    );
    await t.pump();
    return t.widget<UserAvatar>(find.byType(UserAvatar));
  }

  // Le libellé que lit un lecteur d'écran, et que porte l'appui.
  Finder enGrand() => find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.label == "Voir l'avatar en grand",
  );

  testWidgets("en tête-à-tête, l'agent a un avatar plus grand, à ouvrir", (
    t,
  ) async {
    final avatar = await avatarDe(t, _agent, salon(contact: _agent));
    expect(avatar.size, 40);
    expect(enGrand(), findsOneWidget);
  });

  testWidgets('une personne garde son petit avatar', (t) async {
    final avatar = await avatarDe(t, _personne, salon(contact: _personne));
    expect(avatar.size, 32);
    expect(enGrand(), findsNothing);
  });

  testWidgets('dans un groupe, même un agent garde le petit avatar', (t) async {
    final avatar = await avatarDe(t, _agent, salon());
    expect(avatar.size, 32);
    expect(enGrand(), findsNothing);
  });
}
