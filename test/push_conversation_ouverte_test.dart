// Un push de la conversation restée ouverte, application en arrière-plan : il
// était ignoré, et le message n'était jamais annoncé si la synchronisation
// était gelée.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/notification_service.dart';
import 'package:rempart_app/data/services/presence_isolate.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final service = NotificationService.instance;
  final affichees = <Object?>[];
  var demandes = 0;
  var synchronisationMuette = true;

  setUp(() {
    affichees.clear();
    demandes = 0;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (appel) async {
        if (appel.method == 'show') affichees.add(appel.arguments);
        if (appel.method == 'getActiveNotifications') return <Object?>[];
        return true;
      },
    );
    PresenceIsolate.annoncer();
    PresenceIsolate.surMessage = (_) async {
      demandes++;
      if (synchronisationMuette) throw StateError('rien reçu');
    };
    addTearDown(() {
      PresenceIsolate.surMessage = null;
      PresenceIsolate.retirer();
    });
    final ecran = Object();
    service.ouvrirConversation('!a', ecran);
    addTearDown(() => service.fermerConversation(ecran));
  });

  Future<void> pousser(AppLifecycleState etat) async {
    binding.handleAppLifecycleStateChanged(etat);
    await service.notifierPush(roomId: '!a', eventId: r'$e');
  }

  test('en arrière-plan, la synchronisation muette donne l’avis neutre',
      () async {
    synchronisationMuette = true;
    await pousser(AppLifecycleState.paused);
    expect(demandes, 1);
    expect(affichees, isNotEmpty);
  });

  test('en arrière-plan, la synchronisation qui répond ne double pas',
      () async {
    synchronisationMuette = false;
    await pousser(AppLifecycleState.paused);
    expect(demandes, 1);
    expect(affichees, isEmpty);
  });

  test('conversation à l’écran, rien', () async {
    await pousser(AppLifecycleState.resumed);
    expect(demandes, 0);
    expect(affichees, isEmpty);
  });
}
