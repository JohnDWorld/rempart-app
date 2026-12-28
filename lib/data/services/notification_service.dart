import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:matrix/matrix.dart' as matrix;

import '../../core/plateforme.dart';
import '../../core/utils/apercu_notification.dart';
import '../../core/utils/demandes.dart';
import '../models/matrix_extensions.dart';
import '../providers/contenu_notifications.dart';
import 'actions_notification.dart';
import 'actions_notification_arriere_plan.dart';
import 'matrix_service.dart';
import 'presence_isolate.dart';
import 'push_contenu.dart';
import 'statut_presence.dart';
import 'vocal_notification.dart';

/// Notifications locales des nouveaux messages Matrix.
///
/// S'abonne à `client.onNotification`, le flux que le SDK alimente déjà en
/// appliquant les *push rules* du serveur (messages des autres, room non
/// silencieuse, invitations). On ne re-décide donc pas ici de ce qui mérite une
/// notification.
///
/// Portée : tant que le processus de l'app vit (premier plan ou récent en
/// arrière-plan). Une notification quand l'app est tuée demande une chaîne push
/// serveur (pusher Matrix + passerelle), ce que ceci ne remplace pas.
class NotificationService {
  NotificationService._();

  static final NotificationService instance = NotificationService._();

  static const _canalId = 'messages';
  static const _canalNom = 'Messages';

  /// Toutes les conversations d'Android sous une seule entrée « Rempart »,
  /// qui se déroule, plutôt qu'une ligne par conversation dans le bandeau.
  static const _groupe = 'fr.rempart.messages';

  /// Un push confié à l'application vivante (voir [notifierPush]).
  static const _actionPush = 'push';

  /// Le résumé du groupe (« 3 conversations »). Un nombre fixe, hors de la
  /// plage des hachages de room qu'il n'a aucune chance de croiser.
  static const _idResume = 0x52454D50;

  /// Messages gardés par conversation : au-delà, la notification déroulée
  /// déborde de l'écran, et l'application dit le reste.
  static const _messagesGardes = 8;

  /// « Répondre » et « Marquer comme lu », sur chaque notification de
  /// conversation. Android Auto n'affiche une messagerie qu'avec ces deux
  /// actions, chacune marquée de son sens (`semanticAction`) et sans écran à
  /// ouvrir (`showsUserInterface` faux, la valeur par défaut) : la réponse se
  /// dicte, rien ne s'ouvre dans la voiture.
  @visibleForTesting
  static const actionsDeConversation = [
    AndroidNotificationAction(
      actionRepondre,
      'Répondre',
      inputs: [AndroidNotificationActionInput(label: 'Votre réponse')],
      semanticAction: SemanticAction.reply,
    ),
    AndroidNotificationAction(
      actionLu,
      'Marquer comme lu',
      semanticAction: SemanticAction.markAsRead,
    ),
  ];

  final _plugin = FlutterLocalNotificationsPlugin();

  StreamSubscription<matrix.Event>? _abonnement;
  StreamSubscription<matrix.Event>? _reactions;
  bool _pret = false;

  String? _roomOuverte;

  /// Conversation actuellement ouverte : on ne notifie pas ce que
  /// l'utilisateur est déjà en train de lire.
  String? get roomOuverte => _roomOuverte;

  /// L'écran qui a ouvert [roomOuverte], seul à pouvoir la refermer.
  Object? _ecranOuvert;

  /// Ouvrir une conversation efface aussi sa notification en attente.
  ///
  /// Empêcher les nouvelles ne suffisait pas : celle qui avait fait ouvrir
  /// l'application restait dans le bandeau une fois le message lu, et il
  /// fallait la balayer à la main. C'est ici que ça se règle plutôt qu'à
  /// l'appel, pour que tout chemin qui ouvre une conversation en profite.
  void ouvrirConversation(String roomId, Object ecran) {
    _ecranOuvert = ecran;
    _roomOuverte = roomId;
    unawaited(effacerNotification(roomId));
  }

  /// Seul l'écran qui l'a ouverte referme la conversation.
  ///
  /// Toucher la notification d'une conversation déjà ouverte refait la pile
  /// (`go('/home')` puis `push('/chat/…')`), et le nouvel écran s'ouvre AVANT
  /// que l'ancien ne se ferme. Comparer l'identifiant de la room ne suffisait
  /// pas : c'est le même, et l'ancien, en partant, libérait la conversation
  /// que le nouveau affichait. Tout ce qui y arrivait ensuite sonnait,
  /// conversation à l'écran, jusqu'à la réaction 👀 d'un agent à chaque
  /// message (relevé le 2026-11-25).
  void fermerConversation(Object ecran) {
    if (!identical(_ecranOuvert, ecran)) return;
    _ecranOuvert = null;
    _roomOuverte = null;
  }

  /// Retire la notification d'une conversation, si elle est encore affichée.
  ///
  /// L'identifiant est celui de la room, comme à l'affichage : les deux formes
  /// de notification (avec ou sans contenu) le partagent, un seul retrait
  /// suffit donc.
  Future<void> effacerNotification(String roomId) async {
    try {
      // Le plugin n'est pas forcément initialisé : au premier lancement,
      // l'écran de conversation peut s'ouvrir avant lui, et le retrait
      // échouerait en silence. Jamais de demande d'autorisation ici, la
      // méthode est appelée depuis des chemins qui n'attendent rien.
      await init(demanderAutorisation: false);
      await _plugin.cancel(id: roomId.hashCode);
      // Écartée d'office : Android ne la retire pas toujours à temps pour la
      // relecture qui suit.
      await _resumer(retiree: roomId.hashCode);
      await effacerVocaux(roomId: roomId);
    } catch (e) {
      // Le plugin n'est pas initialisé, ou la notification n'existe plus :
      // rien de tout cela ne mérite de remonter à l'utilisateur.
      debugPrint('NotificationService: notification non retirée ($e)');
    }
  }

  /// Appelé quand l'utilisateur touche une notification.
  void Function(String roomId)? onOuvrirRoom;

  /// La conversation d'une notification qui a LANCÉ l'application. Le greffon
  /// ne la passe pas à `onDidReceiveNotificationResponse` (sa documentation le
  /// dit) : elle se lit au démarrage ([_lireLancement]) et attend l'accueil,
  /// seul écran qui garantit une session, comme un partage. Sans cela, toucher
  /// une notification application fermée n'ouvrait que l'accueil.
  final conversationEnAttente = ValueNotifier<String?>(null);
  bool _lancementLu = false;

  /// Rend la conversation en attente, et l'oublie.
  String? prendreConversation() {
    final roomId = conversationEnAttente.value;
    conversationEnAttente.value = null;
    return roomId;
  }

  Future<void> _lireLancement() async {
    if (_lancementLu || estWeb) return;
    _lancementLu = true;
    final details = await _plugin.getNotificationAppLaunchDetails();
    final reponse = details?.notificationResponse;
    final roomId = reponse?.payload;
    if ((details?.didNotificationLaunchApp ?? false) &&
        reponse?.notificationResponseType ==
            NotificationResponseType.selectedNotification &&
        roomId != null &&
        roomId.isNotEmpty) {
      conversationEnAttente.value = roomId;
    }
  }

  /// Prépare le plugin de notifications.
  ///
  /// [demanderAutorisation] doit rester faux hors interface : dans un isolate
  /// d'arrière-plan (réveil par push, application fermée), il n'existe aucune
  /// Activity à qui présenter la demande, et l'appel échoue en
  /// NullPointerException côté Android. Le canal, lui, se crée sans interface.
  Future<void> init({bool demanderAutorisation = true}) async {
    if (_pret) return;
    // Le web n'a pas de notifications locales : le greffon n'y a aucune
    // implémentation et le moindre appel lève. Un navigateur sait notifier,
    // mais par une autre API, et ce n'est pas le sujet de cette version.
    if (estWeb) {
      _pret = true;
      return;
    }

    const parametres = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(),
    );
    await _plugin.initialize(
      settings: parametres,
      onDidReceiveNotificationResponse: (reponse) {
        final roomId = reponse.payload;
        if (roomId != null && roomId.isNotEmpty) {
          onOuvrirRoom?.call(roomId);
        }
      },
      onDidReceiveBackgroundNotificationResponse: traiterActionDeNotification,
    );

    if (estAndroid) {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      // Le canal doit exister avant la première notification (Android 8+).
      await android?.createNotificationChannel(
        const AndroidNotificationChannel(
          _canalId,
          _canalNom,
          description: 'Nouveaux messages reçus',
          importance: Importance.high,
        ),
      );
      // Android 13+ : l'autorisation se demande explicitement, et seulement
      // depuis l'interface (voir [demanderAutorisation]).
      if (demanderAutorisation) {
        await android?.requestNotificationsPermission();
      }
    }

    _pret = true;
  }

  /// Le système autorise-t-il l'affichage de notifications ?
  ///
  /// Question préalable à toute voie de push : sans cette autorisation, le
  /// serveur réveillerait l'application pour une notification qu'Android
  /// jetterait aussitôt. L'utilisateur ne verrait rien et croirait à une panne
  /// de réseau.
  Future<bool> autorisationAccordee() async {
    if (!estAndroid) return true;
    await init(demanderAutorisation: false);
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    return await android?.areNotificationsEnabled() ?? true;
  }

  /// Branche les notifications sur un client Matrix connecté.
  Future<void> ecouter(matrix.Client client) async {
    await init();
    await _lireLancement();
    // Les vocaux de notifications balayées : rien ne prévient l'application.
    unawaited(effacerVocaux(plusVieuxQue: const Duration(days: 1)));
    // Les boutons des notifications arrivent dans un isolate à part, qui les
    // relaie ici tant que l'application tourne (voir
    // `traiterActionDeNotification`).
    PresenceIsolate.surMessage = (message) => _agir(client, message);
    await _abonnement?.cancel();
    _abonnement = client.onNotification.stream.listen(_suivre);
    // Le SDK ne sait pas évaluer la règle qui fait notifier les réactions à
    // mes messages (voir `MatrixService.activerNotificationsDeReaction`) : il
    // ne les met jamais dans `onNotification`. Mêmes gardes que lui, et
    // `_notifier` ne garde que celles qui visent un de mes messages.
    await _reactions?.cancel();
    _reactions = client.onTimelineEvent.stream
        .where(
          (event) =>
              event.type == matrix.EventTypes.Reaction &&
              client.prevBatch != null &&
              event.senderId != client.userID &&
              event.room.notificationCount > 0,
        )
        .listen(_suivre);
  }

  /// Les notifications en cours de composition, qu'un push rattrapé attend
  /// (voir [_rattraperPush]).
  final _enVol = <Future<void>>{};

  void _suivre(matrix.Event event) {
    final enCours = _notifier(event);
    _enVol.add(enCours);
    unawaited(enCours.whenComplete(() => _enVol.remove(enCours)));
  }

  /// Un push arrivé application vivante : c'est elle qui notifie, mais sa
  /// synchronisation peut être coupée net. Quittée depuis quelques minutes,
  /// l'application reste en mémoire, gelée par Android, sa requête en vol
  /// morte avec. On la relance, puis on attend que les notifications qu'elle
  /// déclenche soient affichées : l'isolate du push, qui attend ce retour
  /// (`PresenceIsolate.demander`), garde le processus dégelé jusque-là.
  Future<void> _rattraperPush() async {
    await MatrixService.instance
        .resynchroniser()
        .timeout(const Duration(seconds: 15));
    // `onNotification` livre ses événements au tour suivant de la boucle.
    await Future<void>.delayed(Duration.zero);
    await Future.wait(_enVol.toList());
  }

  /// À la déconnexion : plus aucun texte du compte à l'écran. L'écoute, elle,
  /// reste branchée, elle ne l'est qu'au démarrage (`arreter` la couperait).
  Future<void> effacerTout() async {
    await _plugin.cancelAll();
    await effacerVocaux();
  }

  Future<void> arreter() async {
    PresenceIsolate.surMessage = null;
    await _abonnement?.cancel();
    _abonnement = null;
    await _reactions?.cancel();
    _reactions = null;
    await _plugin.cancelAll();
    await effacerVocaux();
  }

  /// Notification déclenchée par un push, application éventuellement fermée.
  ///
  /// La charge utile ne porte qu'un identifiant d'événement (`event_id_only`),
  /// et le serveur ne pourrait de toute façon rien dire d'un message chiffré.
  /// Le texte est donc reconstitué **sur l'appareil** par [apercuDuPush], qui
  /// remonte un client Matrix éphémère et déchiffre. Si quoi que ce soit
  /// manque, on retombe sur l'avis neutre.
  ///
  /// Sans `eventId`, rien ne s'affiche : le serveur pousse aussi des mises à
  /// jour de compteur, sans le moindre événement (après un départ de room, une
  /// lecture ailleurs...). Les afficher donnait des « Nouveau message »
  /// fantômes, typiquement juste après la suppression d'un groupe.
  Future<void> notifierPush({String? roomId, String? eventId}) async {
    // Appelée aussi bien depuis l'app que depuis un isolate d'arrière-plan :
    // ne jamais y demander d'autorisation.
    await init(demanderAutorisation: false);
    if (eventId == null) return;
    // À l'écran seulement, comme `_notifier` : quittée conversation ouverte, elle
    // se taisait, et une synchronisation gelée n'annonçait jamais le message.
    if (roomId != null && roomId == roomOuverte && auPremierPlan) return;

    // Application vivante : c'est sa boucle de sync qui livre l'événement
    // déchiffré à `_notifier`, qui notifiera mieux et plus vite. Surtout, poursuivre
    // ouvrirait un **second client Matrix sur la même base**, dont le verrou
    // SQLite est déjà tenu : les deux se le disputent, et au retour dans
    // l'application la synchronisation tombe en erreur, sans plus rien
    // afficher que « hors ligne ».
    //
    // Le test porte sur le processus et non sur ce singleton : dans l'isolate
    // d'arrière-plan, celui-ci vient de naître et se croit toujours
    // déconnecté. C'est précisément ce qui rendait ce garde inopérant quand
    // l'application était en arrière-plan mais vivante, le cas le plus courant
    // puisqu'il suffit d'attendre une réponse en faisant autre chose.
    //
    // Vivante ne veut pas dire qu'elle synchronise : gelée par Android, elle
    // ne recevait plus rien, et ce garde rendait la main sans rien afficher.
    // D'où l'attente de son retour, et l'avis neutre si elle ne répond pas :
    // jamais un message sans notification.
    final traite = await PresenceIsolate.demander(
      {'action': _actionPush, 'roomId': roomId ?? ''},
    );
    if (traite != null) {
      if (!traite) await _afficherNeutre(roomId);
      return;
    }

    // Le réglage est relu ici, et non pris sur le champ `afficherContenu` :
    // dans l'isolate d'arrière-plan, ce singleton vient de naître avec sa
    // valeur par défaut (vrai), et `main.dart` n'y a jamais posé le choix de
    // l'utilisateur. S'y fier montrerait le contenu à quelqu'un qui n'en veut
    // pas, précisément sur l'écran verrouillé.
    if (!await chargerContenuNotifications()) {
      await _afficherNeutre(roomId);
      return;
    }

    final apercu = roomId == null
        ? null
        : await apercuDuPush(roomId: roomId, eventId: eventId);
    if (identical(apercu, dejaLu)) return;
    if (apercu == null || roomId == null) {
      await _afficherNeutre(roomId);
      return;
    }
    await _afficher(id: roomId.hashCode, apercu: apercu, roomId: roomId);
  }

  /// Affiche une notification de message.
  ///
  /// Une notification par conversation, dont l'identifiant est celui de la
  /// room. Sur Android, un message s'y AJOUTE au lieu de remplacer le
  /// précédent : style « conversation », que la flèche déroule pour lire
  /// les derniers messages sans ouvrir l'application, donc sans rien marquer
  /// comme lu. Avant, seul le dernier restait visible.
  Future<void> _afficher({
    required int id,
    required ApercuNotification apercu,
    required String roomId,
  }) async {
    final texte = apercu.texte;
    final expediteur = apercu.expediteur;
    AndroidNotificationDetails android;
    if (estAndroid && texte != null && expediteur != null) {
      android = AndroidNotificationDetails(
        _canalId,
        _canalNom,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.message,
        groupKey: _groupe,
        actions: actionsDeConversation,
        styleInformation: await _conversation(
          id: id,
          nouveau: Message(
            texte,
            DateTime.now(),
            Person(name: expediteur),
            dataMimeType: apercu.audio?.mime,
            dataUri: apercu.audio?.uri,
          ),
          nomGroupe: apercu.nomGroupe,
        ),
      );
    } else {
      android = const AndroidNotificationDetails(
        _canalId,
        _canalNom,
        importance: Importance.high,
        priority: Priority.high,
        groupKey: _groupe,
      );
    }
    await _plugin.show(
      id: id,
      title: apercu.titre,
      body: apercu.corps,
      notificationDetails: NotificationDetails(
        android: android,
        // iOS range lui-même par fil de discussion.
        iOS: DarwinNotificationDetails(threadIdentifier: roomId),
      ),
      payload: roomId,
    );
    await _resumer(arrivee: roomId);
  }

  /// Un bouton de notification relayé par l'isolate d'arrière-plan : c'est le
  /// client de l'application qui agit.
  Future<void> _agir(matrix.Client client, Object? message) async {
    if (message is! Map) return;
    final action = message['action'];
    final roomId = message['roomId'];
    final texte = message['texte'];
    if (action is! String || roomId is! String) return;
    if (action == _actionPush) return _rattraperPush();
    var reussi = false;
    try {
      reussi = await executerActionNotification(
        client,
        action: action,
        roomId: roomId,
        texte: texte is String ? texte : null,
      );
    } catch (e) {
      debugPrint('NotificationService: action impossible ($e)');
    }
    await apresAction(
      action: action,
      roomId: roomId,
      reussi: reussi,
      texte: texte is String ? texte : null,
    );
  }

  /// Suite d'un bouton de notification, une fois l'action menée.
  ///
  /// Une réponse partie retire la notification, comme « Marquer comme lu » :
  /// la conversation est lue. Jusqu'au 2026-10-13, la réponse y était ajoutée
  /// (« Vous : … ») ; or en voiture, la notification est déjà retirée quand
  /// la réponse part, et cette republication en créait une nouvelle, annoncée
  /// comme un message reçu.
  ///
  /// Une réponse qui n'est pas partie revient à sa place, avec son texte :
  /// perdue en silence, elle laisserait l'autre sans nouvelles, et celui qui
  /// l'a dictée en voiture croirait avoir répondu.
  Future<void> apresAction({
    required String action,
    required String roomId,
    required bool reussi,
    String? texte,
  }) async {
    final id = roomId.hashCode;
    if (reussi || action != actionRepondre) {
      await _plugin.cancel(id: id);
      if (action == actionRepondre) await _leverProlongation(id, roomId);
      await _resumer(retiree: id);
      await effacerVocaux(roomId: roomId);
      return;
    }
    await _plugin.show(
      id: id,
      title: 'Réponse non envoyée',
      body: texte,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _canalId,
          _canalNom,
          importance: Importance.high,
          priority: Priority.high,
          groupKey: _groupe,
        ),
      ),
      payload: roomId,
    );
    await _resumer(arrivee: roomId);
  }

  /// Retire une notification à laquelle on vient de répondre depuis le volet.
  ///
  /// Android 15+ la garde « prolongée par la réponse directe »
  /// (`FLAG_LIFETIME_EXTENDED_BY_DIRECT_REPLY`) et refuse que l'application la
  /// retire : seule une mise à jour lève la prolongation (vu sur Android 16).
  /// Si elle est encore là, on la republie donc à l'identique, sans message
  /// neuf, donc sans rien à annoncer, puis on la retire. Le retrait attend que
  /// la mise à jour soit affichée : lancé aussitôt, il l'annulait avant.
  /// En voiture, ou avant Android 15, elle est déjà partie et rien ne se fait.
  ///
  /// ponytail: deux attentes fixes, faute de signal d'Android ; sur un
  /// appareil très lent, la notification peut rester, et se balaie.
  Future<void> _leverProlongation(int id, String roomId) async {
    final android = _android;
    if (android == null) return;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final actives = await android.getActiveNotifications();
      if (!actives.any((n) => n.id == id)) return;
      final style = await android.getActiveNotificationMessagingStyle(id: id);
      if (style == null) return;
      await _plugin.show(
        id: id,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _canalId,
            _canalNom,
            silent: true,
            onlyAlertOnce: true,
            category: AndroidNotificationCategory.message,
            groupKey: _groupe,
            styleInformation: style,
          ),
        ),
        payload: roomId,
      );
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await _plugin.cancel(id: id);
    } catch (e) {
      debugPrint('NotificationService: notification non retirée ($e)');
    }
  }

  /// Les messages déjà affichés pour cette conversation, plus le nouveau.
  ///
  /// Relus dans la notification elle-même plutôt que tenus en mémoire : le
  /// chemin du push tourne dans un isolate qui naît à chaque message, et
  /// n'aurait rien retenu du précédent. Une notification balayée repart de
  /// zéro, ce qui est juste : l'utilisateur l'a écartée.
  Future<MessagingStyleInformation> _conversation({
    required int id,
    required Message nouveau,
    String? nomGroupe,
  }) async {
    var anciens = const <Message>[];
    var titre = nomGroupe;
    try {
      final existante = await _android?.getActiveNotificationMessagingStyle(
        id: id,
      );
      anciens = existante?.messages ?? const [];
      titre ??= existante?.conversationTitle;
    } catch (e) {
      // Style illisible (ancienne notification, sans style) : on repart du
      // seul nouveau message plutôt que de ne rien afficher.
      debugPrint('NotificationService: messages précédents illisibles ($e)');
    }
    final messages = [...anciens, nouveau];
    return MessagingStyleInformation(
      const Person(name: 'Vous'),
      conversationTitle: titre,
      groupConversation: titre != null,
      messages: messages.length > _messagesGardes
          ? messages.sublist(messages.length - _messagesGardes)
          : messages,
    );
  }

  AndroidFlutterLocalNotificationsPlugin? get _android => estAndroid
      ? _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>()
      : null;

  /// Tient à jour le résumé du groupe (« 3 conversations », une ligne par
  /// conversation une fois déroulé).
  ///
  /// Retiré seulement quand plus AUCUNE conversation n'attend : Android
  /// retire avec un résumé toutes les notifications qu'il regroupe. Le retirer
  /// dès qu'il n'en restait qu'une effaçait celle-ci avec lui, sans qu'elle
  /// ait été lue (vu le 2026-09-30 : ouvrir une conversation depuis sa
  /// notification faisait disparaître celle d'une autre). Avec une seule
  /// conversation, Android n'affiche de toute façon qu'elle, sans l'en-tête.
  ///
  /// [arrivee] est la conversation qui vient de notifier : c'est elle que le
  /// résumé ouvre (voir [conversationDuResume]).
  Future<void> _resumer({int? retiree, String? arrivee}) async {
    final android = _android;
    if (android == null) return;
    try {
      final actives = await android.getActiveNotifications();
      final conversations = [
        for (final n in actives)
          if (n.groupKey == _groupe && n.id != _idResume && n.id != retiree) n,
      ];
      if (conversations.isEmpty) {
        await _plugin.cancel(id: _idResume);
        return;
      }
      final cible = conversationDuResume(
        enAttente: [for (final n in conversations) n.payload].nonNulls.toList(),
        arrivee: arrivee,
        precedente: [
          for (final n in actives)
            if (n.id == _idResume) n.payload,
        ].nonNulls.firstOrNull,
      );
      final nombre = conversations.length == 1
          ? '1 conversation'
          : '${conversations.length} conversations';
      await _plugin.show(
        id: _idResume,
        title: 'Rempart',
        body: nombre,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _canalId,
            _canalNom,
            importance: Importance.high,
            priority: Priority.high,
            groupKey: _groupe,
            setAsGroupSummary: true,
            // Toucher le résumé ne le retire pas : Android retirerait avec lui
            // toutes les conversations du groupe, non lues comprises. Celle
            // qu'il ouvre s'efface d'elle-même (`roomOuverte`).
            autoCancel: false,
            // Le résumé ne sonne pas : chaque conversation l'a déjà fait.
            groupAlertBehavior: GroupAlertBehavior.children,
            onlyAlertOnce: true,
            styleInformation: InboxStyleInformation(
              [
                for (final n in conversations)
                  [n.title, n.body].whereType<String>().join(' : '),
              ],
              contentTitle: 'Rempart',
              summaryText: nombre,
            ),
          ),
        ),
        payload: cible,
      );
    } catch (e) {
      debugPrint('NotificationService: résumé non mis à jour ($e)');
    }
  }

  /// La conversation qu'ouvre le résumé du groupe : celle qui vient
  /// d'arriver, sinon celle qu'il ouvrait déjà si elle attend encore, sinon
  /// la première qui attend. Sans elle, toucher le paquet replié
  /// (« Rempart · 3 conversations ») n'ouvrait que l'accueil.
  @visibleForTesting
  static String? conversationDuResume({
    required List<String> enAttente,
    String? arrivee,
    String? precedente,
  }) =>
      arrivee ??
      (enAttente.contains(precedente) ? precedente : enAttente.firstOrNull);

  /// Avis sans expéditeur ni texte, affiché quand on n'a rien à dire (réveil
  /// par push) ou quand l'utilisateur ne veut rien voir (réglage).
  Future<void> _afficherNeutre(String? roomId) async {
    await _plugin.show(
      id: (roomId ?? 'rempart').hashCode,
      title: 'Rempart',
      body: 'Nouveau message',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _canalId,
          _canalNom,
          importance: Importance.high,
          priority: Priority.high,
          groupKey: _groupe,
        ),
        iOS: DarwinNotificationDetails(),
      ),
      payload: roomId,
    );
    await _resumer(arrivee: roomId);
  }

  /// L'utilisateur accepte-t-il de voir ses messages dans les notifications ?
  ///
  /// Posé par `main.dart` au démarrage et par l'écran des réglages. Le service
  /// vit hors de Riverpod (il est appelé depuis la boucle de sync et depuis un
  /// isolate), d'où ce simple champ plutôt qu'une lecture de provider.
  bool afficherContenu = true;

  Future<void> _notifier(matrix.Event event) async {
    try {
      final room = event.room;
      // Rien à signaler pour la conversation déjà à l'écran. À l'écran
      // seulement : quittée conversation ouverte, Rempart taisait tous ses
      // messages, qui arrivaient sans notification.
      if (room.id == roomOuverte && auPremierPlan) return;

      // Une invitation. D'un connu, elle est acceptée d'office et le message
      // qui suivra notifiera : rien à dire. D'un inconnu, c'est une demande,
      // annoncée sans rien de son contenu.
      if (event.type == matrix.EventTypes.RoomMember &&
          event.content['membership'] == 'invite' &&
          event.stateKey == room.client.userID) {
        if (MatrixService.instance.estConnu(event.senderId)) return;
        if (!afficherContenu) {
          await _afficherNeutre(room.id);
          return;
        }
        await _afficher(
          id: room.id.hashCode,
          apercu: apercuDemande(
            nomInviteur: await nomDeLExpediteurPourNotification(event),
            nomGroupe: room.name.isEmpty ? null : room.name,
          ),
          roomId: room.id,
        );
        return;
      }

      // Une réaction : à annoncer, mais seulement si elle vise un de nos
      // propres messages. Dans un groupe, relayer toutes celles que les
      // autres s'échangent ferait un vacarme dont personne ne veut.
      final symbole = event.symboleReaction;
      if (symbole != null) {
        // Le serveur ne pousse plus les réactions de mes bots (voir
        // `corpsRegleBot`), mais ce chemin ne lit pas les règles : le 👀 d'un
        // agent à chaque message sonnerait encore, application ouverte.
        if (MatrixService.instance.estUnDeMesBots(event.senderId)) return;
        final cible = event.cibleReaction;
        if (cible == null) return;
        final vise = await room.getEventById(matrix.EventId(cible));
        if (vise == null || vise.senderId != room.client.userID) return;
        if (!afficherContenu) {
          await _afficherNeutre(room.id);
          return;
        }
        await _afficher(
          id: room.id.hashCode,
          apercu: composerApercu(
            texte: 'a réagi $symbole à votre message',
            nomExpediteur: await nomDeLExpediteurPourNotification(event),
            nomRoom: room.name.isEmpty ? null : room.name,
          ),
          roomId: room.id,
        );
        return;
      }

      if (!afficherContenu) {
        await _afficherNeutre(room.id);
        return;
      }

      final evenement = await _dechiffre(event);
      final apercu = composerApercu(
        texte: texteDeNotification(evenement),
        nomExpediteur: await nomDeLExpediteurPourNotification(event),
        nomRoom: room.name.isEmpty ? null : room.name,
      ).avecAudio(await vocalPourNotification(evenement));

      await _afficher(id: room.id.hashCode, apercu: apercu, roomId: room.id);
    } catch (e) {
      // Une notification ratée ne doit jamais casser la boucle de sync.
      debugPrint('NotificationService: notification ignorée ($e)');
    }
  }

  /// Le message, déchiffré si besoin.
  Future<matrix.Event> _dechiffre(matrix.Event event) async {
    if (event.type != matrix.EventTypes.Encrypted) return event;
    // L'événement arrive chiffré : sans déchiffrement, le corps est vide.
    final chiffrement = event.room.client.encryption;
    return chiffrement == null
        ? event
        : await chiffrement.decryptRoomEvent(event);
  }

  /// Ce que la notification dit d'un message déjà déchiffré.
  ///
  /// `texteApercu` et non le corps brut, comme le chemin de l'arrière-plan
  /// (`push_contenu`) : le corps d'une pièce jointe est son nom de fichier, et
  /// la notification affichée application ouverte annonçait encore
  /// « vocal_1788….m4a » (relevé le 2026-10-04). Il masque aussi les secrets.
  @visibleForTesting
  static String texteDeNotification(matrix.Event evenement) {
    final texte = evenement.texteApercu.trim();
    return texte.isEmpty ? 'Nouveau message' : texte;
  }
}
