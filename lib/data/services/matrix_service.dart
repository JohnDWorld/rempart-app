import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as flutter_vod;
import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import '../../core/constants/matrix_constants.dart';
import '../../core/plateforme.dart';
import '../../core/utils/activite.dart';
import '../../core/utils/demandes.dart';
import '../../core/utils/dimensions_image.dart';
import '../../core/utils/envois_en_attente.dart';
import '../../core/utils/reactions.dart';
import '../../core/utils/reponse_bouton.dart';
import '../models/matrix_extensions.dart';
import 'analyse_video.dart';
import 'base_rempart.dart';
import 'changer_de_cle.dart';
import 'cle_a_noter.dart';
import 'client_rempart.dart';
import 'compression_image.dart';
import 'contenu_media.dart';
import 'enregistrement_photos.dart';
import 'fichier_en_flux.dart';
import 'notification_service.dart';
import 'preferences_compte.dart';
import 'reparation_fil.dart';
import 'statut_presence.dart';

/// Service pour la gestion de la connexion et des opérations Matrix
class MatrixService {
  MatrixService._();

  static final MatrixService instance = MatrixService._();

  Client? _client;
  bool _isInitialized = false;

  /// Client Matrix (null si non initialisé)
  Client? get client => _client;

  /// Appareil retiré du compte : à l'application de se déconnecter en entier,
  /// sans quoi la session Supabase rouvrait une session Matrix.
  void Function()? surSessionRetiree;

  bool get sessionRetiree {
    final client = _client;
    return client is ClientRempart && client.sessionRetiree;
  }

  void sessionRetireeTraitee() {
    final client = _client;
    if (client is ClientRempart) client.sessionRetiree = false;
  }

  /// Vérifie si le service est initialisé
  bool get isInitialized => _isInitialized;

  /// Vérifie si l'utilisateur est connecté
  bool get isLoggedIn => _client?.isLogged() ?? false;

  /// ID de l'utilisateur courant
  String? get currentUserId => _client?.userID;

  /// Initialisation en cours, partagée par tous les appelants.
  ///
  /// `_isInitialized` ne se pose qu'à la **fin** : deux appels rapprochés le
  /// trouvaient tous deux à faux et repartaient ensemble. Sur le web, où le
  /// WASM de vodozemac se télécharge, la fenêtre dure le temps d'un transfert,
  /// et le second appel levait « Should not initialize flutter_rust_bridge
  /// twice ». La page restait alors sur « Non connecté à Matrix » après chaque
  /// rechargement, alors que la session, elle, était bien là.
  ///
  /// Le cas se produit sans rien faire d'anormal : l'écran des conversations
  /// se reconstruit quand la fenêtre change de disposition (une colonne, puis
  /// deux), et chaque montage demande sa connexion.
  Future<void>? _initialisation;

  /// Initialise le client Matrix
  Future<void> init() {
    final encours = _initialisation;
    if (encours != null) return encours;
    final future = _init();
    _initialisation = future;
    // Un échec ne doit pas se figer : sans cela, « Réessayer » rejouerait la
    // même erreur au lieu de tenter à nouveau.
    unawaited(future.catchError((Object _) => _initialisation = null));
    return future;
  }

  /// Les fils troués avant REMPART-115, réparés une fois (voir
  /// [ReparationFil]).
  ReparationFil? reparationFil;

  Future<void> _preparerReparation(Client client) async {
    final reparation = ReparationFil(client);
    try {
      await reparation.preparer();
    } catch (e) {
      // Rien ne doit empêcher l'application de démarrer : au prochain.
      debugPrint('Matrix: réparation du fil non préparée ($e)');
      return;
    }
    reparationFil = reparation;
    // Un sync reçu dit que le serveur répond.
    client.onSync.stream.listen((_) => unawaited(reparation.reparer()));
    client.onCacheCleared.stream
        .listen((_) => unawaited(reparation.oublier()));
  }

  Future<void> _init() async {
    if (_isInitialized) return;

    // Initialiser vodozemac (crypto E2E) AVANT le client : le SDK n'active
    // le chiffrement que si vodozemac est déjà initialisé.
    if (!vod.isInitialized()) {
      await flutter_vod.init();
    }

    // Sur le web, ni sqflite ni chemin de fichier : le SDK bascule tout seul
    // sur IndexedDB quand on ne lui donne pas de base. Lui passer une base
    // SQLite ferait lever `path_provider` avant même l'ouverture.
    // Sur téléphone, `BaseRempart` garde sur le disque le fichier des médias
    // en attente d'envoi, pour qu'ils repartent après un redémarrage (voir sa
    // documentation).
    final MatrixSdkDatabase matrixDb;
    if (estWeb) {
      matrixDb = BaseRempartWeb(MatrixConstants.applicationName);
      await matrixDb.open();
    } else {
      final dossier = await _getDatabasePath();
      matrixDb = BaseRempart(
        MatrixConstants.applicationName,
        dossier: Directory('$dossier/envois'),
        database: await openDatabase(
          '$dossier/${MatrixConstants.applicationName}.db',
        ),
      );
      await matrixDb.open();
    }

    // `ClientRempart` et non `Client` : il refuse d'écrire en clair dans un
    // salon chiffré quand vodozemac n'a pas démarré (voir sa documentation).
    _client = ClientRempart(
      MatrixConstants.applicationName,
      database: matrixDb,
      // Sans cette déclaration, le SDK jette **toutes** les demandes de
      // vérification entrantes, en silence : `handleToDeviceEvent` sort
      // immédiatement si `verificationMethods` est vide. Un autre appareil
      // pouvait donc demander à se vérifier sans que rien n'apparaisse ici.
      // Vu à l'essai, avec un client tiers qui attendait dans le vide.
      verificationMethods: {
        KeyVerificationMethod.emoji,
        KeyVerificationMethod.numbers,
        // Afficher un QR est possible partout ; le scanner suppose une
        // caméra, que le navigateur n'offre pas de façon fiable. Déclarer
        // `qrScan` sur le web ferait proposer à l'utilisateur un choix qui
        // n'aboutirait jamais.
        KeyVerificationMethod.qrShow,
        if (!estWeb) KeyVerificationMethod.qrScan,
      },
      // Vignettes de photos par le codec natif, en qualité 75 : le SDK les
      // encodait en qualité 100, cinq fois plus lourdes.
      customImageResizer: CompressionImage.vignette,
      // Un message écrit hors ligne attend le réseau au lieu de passer en
      // échec au bout d'une minute (voir `delaiEnvoi`).
      sendTimelineEventTimeout: delaiEnvoi,
    )..surSessionRetiree = () => surSessionRetiree?.call();
    _brancherVerifications();

    // Restaurer la session précédente si elle existe.
    //
    // `waitForFirstSync` vaut vrai par défaut : l'initialisation attend alors
    // un `/sync` complet avec le serveur. Serveur injoignable (VPN coupé,
    // métro, wifi captif) et l'application ne démarrait jamais, écran noir
    // sans message ni bouton. La base locale contient déjà les conversations :
    // on ouvre dessus, la synchronisation rattrape ensuite.
    await _client!.init(waitForFirstSync: false);

    debugPrint(
      'Matrix: chiffrement client activé = ${_client!.encryptionEnabled}',
    );

    _isInitialized = true;

    await _preparerReparation(_client!);

    // Les capacités du serveur sont mises en cache **3 jours** par le SDK, sur
    // disque. Après une mise à jour du serveur, l'app continue donc de croire
    // qu'il ne sait pas servir les médias authentifiés, et tape l'ancienne
    // route, gelée depuis Matrix 1.11 : tous les avatars retombent en 404
    // pendant trois jours. On rafraîchit une fois au démarrage, en tâche de
    // fond pour ne pas retarder l'affichage.
    unawaited(() async {
      try {
        // 1 ms et non `Duration.zero` : à zéro, le SDK interroge bien le
        // serveur mais n'écrit rien en cache, et l'appel suivant relit la
        // valeur périmée. Une durée non nulle force la relecture ET la
        // réécriture.
        await _client!
            .getVersions(cacheLifetime: const Duration(milliseconds: 1));
      } catch (e) {
        // Le cache précédent reste utilisable : hors ligne, ce n'est pas grave.
        debugPrint('Matrix: capacités du serveur non rafraîchies ($e)');
      }
    }());

    // Auto-accepter les invitations entrantes : UX messenger (Signal/Telegram),
    // la conversation apparaît toute seule chez le destinataire, sans étape
    // « accepter ». Sans ça, une invitation reste invisible (roomsProvider ne
    // liste que les rooms `join`).
    _setupAutoJoinInvites();

    // Notifications locales des nouveaux messages : le SDK filtre déjà via les
    // push rules, on se contente de les afficher.
    final client = _client;
    if (client != null) {
      unawaited(NotificationService.instance.ecouter(client));
      if (client.isLogged()) {
        unawaited(activerNotificationsDeReaction());
        unawaited(_reprendreEnvois(client));
      }
      // Photos reçues vers la galerie, si l'utilisateur l'a demandé.
      unawaited(EnregistrementPhotos.instance.ecouter(client));
      // En ligne à l'écran seulement, ou selon le statut choisi.
      StatutPresence.instance.brancher(client);
      // Les réglages qui suivent le compte (thème, emoji « j'aime »...).
      PreferencesCompte.instance.brancher(client);
      unawaited(_renommerAppareil(client));
    }
  }

  /// Jusqu'au 2026-10-01, toute session s'appelait « Rempart Messenger » :
  /// « Appareils connectés » ne distinguait pas un navigateur d'un téléphone.
  /// Une session ouverte avant prend son vrai nom à son prochain démarrage.
  /// Seul l'ancien nom est remplacé : un nom posé ailleurs reste.
  Future<void> _renommerAppareil(Client client) async {
    final id = client.deviceID;
    if (id == null || !client.isLogged()) return;
    try {
      final appareil = await client.getDevice(id);
      if (appareil.displayName != MatrixConstants.applicationName) return;
      await client.updateDevice(id, displayName: nomDeCetAppareil());
    } catch (e) {
      // Hors ligne : ce sera pour le prochain démarrage.
      debugPrint('Matrix: appareil non renommé ($e)');
    }
  }

  final Set<String> _joiningInvites = {};
  final Set<String> _markedDirect = {};

  /// Mxid des bots de l'utilisateur (« Mes bots »), connus d'office : ses
  /// agents l'invitent dans leurs salons, et onze demandes à valider pour ses
  /// propres agents n'auraient aucun sens. Rempli au démarrage de session.
  Set<String> _mesBots = const {};

  /// Faux tant que la passerelle n'a pas répondu : une liste vide ne dit pas
  /// alors « aucun bot », et rien ne doit être retiré sur cette foi.
  bool _mesBotsCharges = false;

  void definirMesBots(Iterable<String> mxids) {
    _mesBots = mxids.toSet();
    _mesBotsCharges = true;
    _autoJoinInvites();
    // Leurs réactions (le 👀 d'un agent à chaque message) ne sonnent pas.
    unawaited(activerNotificationsDeReaction());
  }

  bool estUnDeMesBots(String mxid) => _mesBots.contains(mxid);

  /// L'auteur d'une invitation : l'expéditeur de notre propre événement de
  /// membre, seul état que le serveur livre avant qu'on ait rejoint.
  String? inviteurDe(Room room) {
    final moi = _client?.userID;
    if (moi == null) return null;
    return room.getState(EventTypes.RoomMember, moi)?.senderId;
  }

  bool estConnu(String mxid) => inviteurConnu(
        mxid,
        tetesATetes: _client?.directChats ?? const {},
        mesBots: _mesBots,
      );

  /// Invitations d'inconnus, en attente d'une décision (écran `/demandes`).
  ///
  /// Une invitation dont l'auteur n'est pas encore rechargé (voir
  /// `requestUser` dans `_autoJoinInvites`) n'est pas montrée : on ne saurait ni la nommer
  /// ni la bloquer, et celle d'un connu serait prise à tort pour une demande.
  /// Elle apparaît au battement suivant.
  List<Room> get demandes => [
        for (final room in _client?.rooms ?? const <Room>[])
          if (room.membership == Membership.invite)
            if (inviteurDe(room) case final inviteur?)
              if (!estConnu(inviteur)) room,
      ];

  /// Écoute les syncs et rejoint automatiquement les rooms où l'on est invité
  /// **par quelqu'un de connu** (voir `inviteurConnu`). Les autres
  /// invitations deviennent des demandes.
  void _setupAutoJoinInvites() {
    _client?.onSync.stream.listen((_) => _autoJoinInvites());
    // Passe initiale : des invitations peuvent déjà être là au démarrage.
    _autoJoinInvites();
  }

  /// Force une synchronisation immédiate et attend qu'elle se termine.
  ///
  /// La boucle de sync se rattrape déjà seule (le SDK réessaie toutes les
  /// 3 secondes après une erreur) ; cette méthode sert au geste « tirer pour
  /// rafraîchir », qui doit rendre la main vite et non attendre la fin du
  /// long-poll en cours. D'où l'abandon préalable : sans lui, `oneShotSync`
  /// se contente d'attendre la requête déjà en vol, jusqu'à sa fin.
  ///
  /// Sans attente côté serveur : le push qui la déclenche dit déjà qu'il y a
  /// du nouveau. Avec 10 s d'attente, plus les 3 s que le SDK laisse entre
  /// deux synchronisations, elle finissait vers 13 s quand l'application
  /// avait déjà le message, et au-delà des 15 s accordées par
  /// `NotificationService._rattraperPush` dans 8 cas sur 54 (journaux de
  /// Synapse, semaine du 14 décembre 2026) : l'avis neutre remplaçait alors
  /// la notification complète du salon (REMPART-42).
  Future<void> resynchroniser() async {
    final client = _client;
    if (client == null || !client.isLogged()) return;
    await client.abortSync();
    try {
      await client.oneShotSync(timeout: Duration.zero);
    } finally {
      // `abortSync` a coupé la boucle de fond : sans ça, plus rien ne
      // syncerait après un rafraîchissement manuel.
      client.backgroundSync = true;
    }
  }

  Future<void> _autoJoinInvites() async {
    final client = _client;
    if (client == null) {
      return;
    }
    for (final room in client.rooms) {
      if (room.membership == Membership.invite) {
        // Au démarrage, le SDK ne recharge de la base que l'état « important »
        // (nom, avatar, chiffrement). Les événements de membre, dont celui de
        // l'invitation, vivent dans une table à part que même `postLoad` ne
        // relit pas : après un redémarrage, on ne savait plus QUI invitait.
        // La demande s'affichait « Contact inconnu », Bloquer ne visait
        // personne, et l'invitation d'un de ses propres agents restait en
        // demande (essai du 2026-09-28). `requestUser` relit cette table.
        // `requestProfile: false` : son repli fabriquerait un membre dont
        // l'expéditeur serait nous-même.
        final moi = client.userID;
        if (moi != null && inviteurDe(room) == null) {
          await room.requestUser(
            moi,
            requestProfile: false,
            ignoreErrors: true,
          );
        }
        // Un inconnu n'entre plus d'office : son invitation attend une
        // décision (écran `/demandes`). Avant le 2026-09-28, toute invitation
        // était acceptée au sync suivant, et n'importe quel inscrit pouvait
        // écrire à n'importe qui, ou l'ajouter à un groupe.
        final inviteur = inviteurDe(room);
        if (inviteur == null || !estConnu(inviteur)) continue;
        if (!_joiningInvites.add(room.id)) {
          continue; // déjà un join en cours pour cette room
        }
        // `is_direct` n'est lisible que sur l'invitation (avant de rejoindre) :
        // on capture l'expéditeur du DM ici pour le réinscrire dans m.direct.
        final dmUser = room.directChatMatrixID;
        try {
          await room.join();
          if (dmUser != null) {
            await room.addToDirectChat(dmUser);
          }
          debugPrint('Matrix: invitation auto-acceptée (${room.id})');
        } catch (e) {
          debugPrint('Matrix: échec auto-join ${room.id}: $e');
          _joiningInvites.remove(room.id); // réessayer au prochain sync
        }
        continue;
      }

      // Rooms rejointes ressemblant à un tête-à-tête (sans nom, un seul autre
      // membre) mais non marquées m.direct : les réinscrire, sinon isDirectChat
      // reste faux (présence, titre de repli). Cas typique : invitation
      // auto-rejointe avant ce correctif, ou reçue sans is_direct.
      if (room.membership == Membership.join &&
          room.directChatMatrixID == null &&
          room.name.isEmpty &&
          !_markedDirect.contains(room.id)) {
        final heroes = room.summary.mHeroes;
        final contact =
            (heroes != null && heroes.length == 1) ? heroes.first : null;
        if (contact == null) {
          continue; // heroes pas encore chargés : réessayer au prochain sync
        }
        _markedDirect.add(room.id);
        try {
          await room.addToDirectChat(UserId(contact));
          debugPrint('Matrix: room marquée directe (${room.id} <- $contact)');
        } catch (e) {
          debugPrint('Matrix: échec marquage direct ${room.id}: $e');
          _markedDirect.remove(room.id); // réessayer au prochain sync
        }
      }
    }
  }

  /// Obtient le chemin de la base de données
  /// Aligne le nom affiché côté Matrix sur celui du profil Supabase.
  ///
  /// Les noms vivent dans Supabase, et Matrix n'en savait rien : le serveur ne
  /// connaissait que `u_<uuid>`. Or tout ce qui lit un nom **hors de
  /// l'application** passe par le profil Matrix, et se retrouvait donc devant
  /// un identifiant illisible :
  ///
  /// - la notification composée dans l'isolate d'arrière-plan, qui n'a aucun
  ///   accès à Supabase et retombait sur « Rempart » faute de nom ;
  /// - les bots, qui résolvent l'auteur d'un message de groupe par
  ///   `/profile/{mxid}/displayname` pour donner le fil au modèle.
  ///
  /// Best-effort : un échec ne doit pas gêner la connexion. Rien n'est envoyé
  /// si le nom est vide, inchangé, ou n'est qu'un identifiant (Synapse pose le
  /// localpart par défaut, et il ne faut surtout pas le recopier).
  Future<void> harmoniserNomAffiche(String? nom) async {
    final client = _client;
    final voulu = nom?.trim() ?? '';
    if (client == null || !client.isLogged() || voulu.isEmpty) return;
    final userId = client.userID;
    if (userId == null || estUnIdentifiant(voulu, userId)) return;

    try {
      // La lecture ne doit jamais empêcher l'écriture : sur un compte qui n'a
      // jamais eu de profil, Synapse répond M_UNKNOWN « No row found », et
      // remonter cette erreur reviendrait à ne poser le nom que là où il y en
      // avait déjà un, c'est-à-dire nulle part où c'était utile.
      String? actuel;
      try {
        actuel = (await client.getProfileFromUserId(userId)).displayName;
      } catch (_) {
        actuel = null;
      }
      if (actuel == voulu) return;
      await client.setProfileField(userId, 'displayname', {
        'displayname': voulu,
      });
      debugPrint('Matrix: nom affiché harmonisé');
    } catch (e) {
      // Serveur ancien, hors ligne, permission refusée : sans conséquence, le
      // nom reste résolu depuis Supabase partout où l'app le peut.
      debugPrint('Matrix: nom affiché non harmonisé ($e)');
    }
  }

  Future<String> _getDatabasePath() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return dir.path;
    } catch (e) {
      return '.';
    }
  }

  /// Connexion avec identifiants Matrix
  Future<LoginResponse> login({
    required String username,
    required String password,
  }) async {
    if (!_isInitialized) {
      await init();
    }

    // Configurer le homeserver
    await _client!.checkHomeserver(
      Uri.parse(MatrixConstants.homeserver),
    );

    // Se connecter
    final idConvenu = attendLeTelephone() && !_idConvenuPris ? _idParQr : null;
    final reponse = await _client!.login(
      LoginType.mLoginPassword,
      identifier: AuthenticationUserIdentifier(user: username),
      password: password,
      deviceId: idConvenu,
      initialDeviceDisplayName: nomDeCetAppareil(),
    );
    // Une session neuve n'a aucun fil troué.
    await reparationFil?.oublier();
    // Une seule fois : un identifiant d'appareil ne se réemploie pas.
    if (idConvenu != null) _idConvenuPris = true;
    return reponse;
  }

  /// Session ouverte par QR sur CET appareil : son identifiant est convenu
  /// avec le téléphone, qui vient la confirmer de lui-même.
  String? _idParQr;
  DateTime? _ouverteParQr;
  bool _idConvenuPris = false;

  void annoncerSessionParQr(String deviceId) {
    _idParQr = deviceId;
    _ouverteParQr = DateTime.now();
    _idConvenuPris = false;
  }

  /// Vrai tant que le téléphone qui a scanné peut encore venir confirmer.
  bool attendLeTelephone([Duration delai = const Duration(minutes: 2)]) {
    final depuis = _ouverteParQr;
    return depuis != null && DateTime.now().difference(depuis) < delai;
  }

  /// Vrai si [demande] est la confirmation attendue du téléphone : on l'accepte
  /// sans rien demander, la décision a été prise là-bas.
  bool accepteSeule(KeyVerification demande) {
    if (!attendLeTelephone() ||
        _client?.deviceID != _idParQr ||
        demande.userId != _client?.userID) {
      return false;
    }
    _confirmationDemandee = true;
    return true;
  }

  /// Depuis le téléphone : confirme la session que l'on vient d'ouvrir par QR,
  /// dès qu'elle publie ses clés. Rend null si elle n'apparaît pas (appareil
  /// d'une version d'avant, qui demandera lui-même).
  Future<KeyVerification?> confirmerSessionParQr(String deviceId) async {
    for (var essai = 0; essai < 30; essai++) {
      await _client?.updateUserDeviceKeys();
      final demande = await verifierAppareil(deviceId);
      if (demande != null) return demande;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return null;
  }

  /// Inscription d'un nouvel utilisateur
  Future<void> register({
    required String username,
    required String password,
    String? displayName,
  }) async {
    if (!_isInitialized) {
      await init();
    }

    await _client!.checkHomeserver(
      Uri.parse(MatrixConstants.homeserver),
    );

    debugPrint(
        'Matrix register: username=$username, homeserver=${MatrixConstants.homeserver}');

    // Inscription avec dummy auth pour serveur sans vérification
    try {
      await _client!.register(
        username: username,
        password: password,
        initialDeviceDisplayName: nomDeCetAppareil(),
        auth: AuthenticationData(type: AuthenticationTypes.dummy),
      );
    } catch (e) {
      // Si l'erreur est liée à UIA, essayer sans auth
      debugPrint('Register with dummy failed: $e, trying without auth...');
      await _client!.register(
        username: username,
        password: password,
        initialDeviceDisplayName: nomDeCetAppareil(),
      );
    }

    // Un nom absent n'est pas une erreur, et un echec de pose non plus :
    // arriver sans nom affiche est un desagrement, refuser l'inscription pour
    // cela en serait un vrai.
    if (displayName != null && displayName.isNotEmpty) {
      try {
        await definirNomAffiche(displayName);
      } catch (e) {
        debugPrint('Failed to set display name: $e');
      }
    }
  }

  // ============================================
  // Durcissement E2E (cross-signing + sauvegarde de clés)
  // ============================================

  /// Fait notifier les réactions à mes messages, que Matrix passe sous silence.
  ///
  /// Dans Rempart, une réaction est la façon de répondre à un agent qui
  /// demande une validation, et ne pas savoir qu'on a été lu vide le geste de
  /// son sens. Jusqu'au 2026-10-08, on désactivait `.m.rule.reaction`, ce qui
  /// ne suffisait pas : aucune autre règle par défaut ne vise le type
  /// `m.reaction`, et une réaction de Rempart part en clair (le SDK ne chiffre
  /// pas un événement fait d'une seule relation). Rien ne la poussait donc.
  ///
  /// La règle posée ici (`corpsRegleReactions`) ne vise que les réactions à
  /// mes messages. En `override`, elle passe avant `.m.rule.reaction`. Le SDK
  /// ne sait pas évaluer sa condition MSC3664 et l'ignore : quand
  /// l'application tourne, c'est `NotificationService` qui repère ces
  /// réactions.
  ///
  /// Vérifiée à chaque démarrage, et pas seulement à la connexion : la règle
  /// vit côté compte, et une session ouverte avant ce correctif ne l'aurait
  /// jamais reçue. Elle n'est reposée que si elle manque : reposée, elle
  /// remonte en tête et passerait devant celles qui taisent les réactions de
  /// mes bots (`planReglesReactions`). Best-effort : un serveur qui refuse ne
  /// doit rien bloquer. Les appels s'enchaînent, jamais en parallèle : deux
  /// passes croisées poseraient les règles dans le désordre.
  Future<void> activerNotificationsDeReaction() =>
      _reglesDeReaction = _reglesDeReaction.then((_) => _reglerReactions());

  Future<void> _reglesDeReaction = Future.value();

  Future<void> _reglerReactions() async {
    final client = _client;
    final moi = client?.userID;
    if (client == null || moi == null) return;
    try {
      final regles =
          await client.request(RequestType.GET, '/client/v3/pushrules/');
      final global = regles['global'];
      final override = global is Map ? global['override'] : null;
      final plan = planReglesReactions(
        override: [
          if (override is List)
            for (final regle in override)
              if (regle is Map && regle['rule_id'] is String)
                regle['rule_id'] as String,
        ],
        bots: _mesBotsCharges ? _mesBots : null,
      );
      String chemin(String id) =>
          '/client/v3/pushrules/global/override/${Uri.encodeComponent(id)}';
      if (plan.reposerReactions) {
        await client.request(
          RequestType.PUT,
          chemin(regleReactions),
          query: {'after': ?plan.apres},
          data: corpsRegleReactions(moi),
        );
      }
      for (final bot in plan.placer) {
        await client.request(
          RequestType.PUT,
          chemin(regleBot(bot)),
          query: {'before': regleReactions},
          data: corpsRegleBot(bot),
        );
      }
      for (final id in plan.retirer) {
        await client.request(RequestType.DELETE, chemin(id));
      }
    } catch (e) {
      debugPrint('MatrixService: règles de réaction non posées ($e)');
    }
  }

  /// Met en place, ou déverrouille sur un appareil connu, le durcissement E2E :
  /// SSSS (passphrase = mot de passe utilisateur) + cross-signing + sauvegarde
  /// de clés en ligne, puis auto-vérifie cet appareil.
  ///
  /// Retourne la recovery key SI un nouveau SSSS a été créé (à faire sauvegarder
  /// par l'utilisateur), sinon null.
  Future<String?> setupOrUnlockEncryption(
    String passphrase,
    String matrixPassword,
  ) async {
    final client = _client;
    final encryption = client?.encryption;
    if (client == null || encryption == null || !encryption.enabled) {
      return null;
    }

    final crossSigning = encryption.crossSigning;
    final keyManager = encryption.keyManager;

    // Déjà configuré ET en cache sur cet appareil : rien à faire.
    if (crossSigning.enabled &&
        await crossSigning.isCached() &&
        keyManager.enabled &&
        await keyManager.isCached()) {
      return null;
    }

    return _bootstrapE2e(
      passphraseOuverture: passphrase,
      passphraseCible: passphrase,
      matrixPassword: matrixPassword,
      reutiliserSsss: true,
      // Large : la mise en place tourne en tâche de fond, personne ne l'attend
      // à l'écran. Rendre la main au bout de 45 s perdait la clé de
      // récupération d'un coffre qui finissait de se créer (REMPART-102).
      delai: const Duration(minutes: 5),
      // Coupée en route, la suite se reprend ; la clé, elle, ne se remontre pas.
      cleMalgreLEchec: true,
    );
  }

  /// Le coffre de clés du compte est-il monté en entier ? Null tant qu'on ne le
  /// sait pas : pas de session, ou données du compte pas encore arrivées.
  bool? get coffrePret {
    final client = _client;
    final encryption = client?.encryption;
    if (client == null ||
        encryption == null ||
        !encryption.enabled ||
        !client.isLogged() ||
        client.accountData.isEmpty) {
      return null;
    }
    return encryption.ssss.defaultKeyId != null &&
        encryption.crossSigning.enabled &&
        encryption.keyManager.enabled;
  }

  /// Le coffre de clés s'ouvre-t-il avec [phrase] ? Ne modifie rien.
  ///
  /// Faux aussi s'il n'y a pas de coffre, ou pas de chiffrement sur
  /// l'appareil : la question est « cette phrase ouvre-t-elle un coffre
  /// existant », et la réponse n'est oui que dans un seul cas.
  Future<bool> coffreSOuvreAvec(String phrase) async {
    final ssss = _client?.encryption?.ssss;
    if (ssss == null || ssss.defaultKeyId == null) return false;
    try {
      await ssss.open().unlock(keyOrPassphrase: phrase, postUnlock: false);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Re-chiffre le SSSS de [ancienne] vers [nouvelle] phrase secrète et rend la
  /// nouvelle clé de récupération.
  ///
  /// Les secrets (cross-signing, sauvegarde de clés) sont **migrés** vers la
  /// clé neuve, pas réinitialisés : l'historique chiffré reste accessible.
  ///
  /// À appeler AVANT de changer le mot de passe côté Supabase. Tant que ce
  /// dernier n'a pas bougé, l'ancienne phrase secrète est toujours celle du
  /// compte : un échec ici se rattrape par un simple nouvel essai. Dans l'ordre
  /// inverse, l'utilisateur se retrouverait avec un compte au nouveau mot de
  /// passe et des clés fermées par l'ancien, qu'il vient d'abandonner.
  ///
  /// Un dépassement de délai est une erreur, et non un abandon silencieux :
  /// l'appelant doit pouvoir renoncer au changement plutôt que de le poursuivre
  /// sur un résultat incertain.
  Future<String?> rechiffrerSsss(
    String ancienne,
    String nouvelle,
    String matrixPassword,
  ) {
    return _rechiffrer(ancienne, nouvelle, matrixPassword);
  }

  /// Rouvre le coffre avec la **clé de récupération** (ou l'ancien mot de
  /// passe, le SDK reconnaît les deux) et le referme sur le nouveau mot de
  /// passe.
  ///
  /// C'est la voie qui préserve l'historique : les secrets sont migrés vers
  /// une clé neuve plutôt que recréés, donc la sauvegarde de clés reste
  /// lisible et les anciens messages aussi. Rend la nouvelle clé de
  /// récupération, à montrer une fois.
  Future<String?> rouvrirSsssAvec(
    String cleOuPhrase,
    String nouveau,
    String matrixPassword,
  ) {
    return _rechiffrer(cleOuPhrase, nouveau, matrixPassword);
  }

  /// Repart d'un coffre neuf, l'ancien étant définitivement fermé.
  ///
  /// À n'appeler que lorsque ni le mot de passe ni la clé de récupération ne
  /// sont connus : le SSSS, le cross-signing et la sauvegarde de clés en ligne
  /// sont **effacés** puis recréés. Tout ce que l'ancien coffre gardait
  /// devient illisible pour toujours, y compris les messages reçus avant.
  /// Les autres appareils du compte devront être reconfirmés.
  Future<String?> reinitialiserChiffrement(
    String nouveau,
    String matrixPassword,
  ) {
    return _bootstrapE2e(
      passphraseOuverture: nouveau,
      passphraseCible: nouveau,
      matrixPassword: matrixPassword,
      reutiliserSsss: false,
      toutEffacer: true,
      delai: const Duration(seconds: 90),
    );
  }

  /// Referme le coffre sur [cible], tirée en une clé neuve, et rend sa clé de
  /// récupération.
  Future<String?> _rechiffrer(
    String ouverture,
    String cible,
    String matrixPassword,
  ) async {
    const delai = Duration(seconds: 90);
    final encryption = _client?.encryption;
    // Pas encore de coffre : rien à perdre, le SDK le crée.
    if (encryption == null || encryption.ssss.defaultKeyId == null) {
      return _bootstrapE2e(
        passphraseOuverture: ouverture,
        passphraseCible: cible,
        matrixPassword: matrixPassword,
        reutiliserSsss: false,
        delai: delai,
      );
    }
    final cle = await changerDeCle(
      encryption.ssss,
      ouverture,
      cible,
      delai,
      avantBascule: () => CleANoter.marquer(currentUserId),
    );
    // Complète ce qui manquerait au coffre et signe cet appareil. La clé a
    // changé : un échec ici ne doit pas empêcher de la montrer.
    try {
      await _bootstrapE2e(
        passphraseOuverture: cible,
        passphraseCible: cible,
        matrixPassword: matrixPassword,
        reutiliserSsss: true,
      );
    } catch (e) {
      debugPrint('E2E: coffre re-chiffré, suite à reprendre: $e');
    }
    return cle;
  }

  /// Déroule un bootstrap E2E et rend la clé de récupération si une nouvelle
  /// clé SSSS a été créée.
  ///
  /// [passphraseOuverture] ouvre le SSSS déjà en place, [passphraseCible]
  /// chiffre celui d'arrivée. Les deux se confondent au login, où l'on ne fait
  /// que déverrouiller. Elles diffèrent au changement de mot de passe, seul cas
  /// où [reutiliserSsss] vaut faux : refuser la clé existante est précisément
  /// ce qui pousse le SDK à migrer les secrets vers une clé neuve
  /// (`migrateSecretsToKey`) plutôt qu'à rouvrir l'ancienne.
  ///
  /// Un dépassement de [delai] lève. Avec [cleMalgreLEchec], un échec après la
  /// création du coffre rend quand même sa clé de récupération.
  Future<String?> _bootstrapE2e({
    required String passphraseOuverture,
    required String passphraseCible,
    required String matrixPassword,
    required bool reutiliserSsss,
    Duration delai = const Duration(seconds: 45),
    bool toutEffacer = false,
    bool cleMalgreLEchec = false,
  }) async {
    final client = _client;
    final encryption = client?.encryption;
    if (client == null || encryption == null) return null;
    final crossSigning = encryption.crossSigning;

    final completer = Completer<String?>();
    String? cleCreee;
    String? idCree;

    // Répondre à l'UIA (ré-auth) déclenchée par l'upload des clés cross-signing,
    // avec le mot de passe Matrix du compte.
    final uiaSub = client.onUiaRequest.stream.listen((uia) async {
      if (uia.state == UiaRequestState.waitForUser &&
          uia.nextStages.contains(AuthenticationTypes.password)) {
        try {
          await uia.completeStage(
            AuthenticationPassword(
              session: uia.session,
              password: matrixPassword,
              identifier: AuthenticationUserIdentifier(
                user: client.userID!.localpart,
              ),
            ),
          );
        } catch (e) {
          debugPrint('E2E UIA: échec completeStage: $e');
        }
      }
    });

    encryption.bootstrap(
      onUpdate: (bootstrap) async {
        try {
          final state = bootstrap.state;
          if (state == BootstrapState.askWipeSsss) {
            // `toutEffacer` : le coffre ne peut plus être ouvert (mot de passe
            // oublié, clé de récupération perdue), on repart de zéro.
            bootstrap.wipeSsss(toutEffacer);
          } else if (state == BootstrapState.askBadSsss) {
            bootstrap.ignoreBadSecrets(true);
          } else if (state == BootstrapState.askUseExistingSsss) {
            bootstrap.useExistingSsss(!toutEffacer && reutiliserSsss);
          } else if (state == BootstrapState.askUnlockSsss) {
            for (final key in bootstrap.oldSsssKeys!.values) {
              // `keyOrPassphrase` : le SDK reconnaît de lui-même une clé de
              // récupération d'une phrase secrète. L'utilisateur peut donc
              // coller l'une ou l'autre sans qu'on lui demande laquelle.
              await key.unlock(keyOrPassphrase: passphraseOuverture);
            }
            bootstrap.unlockedSsss();
          } else if (state == BootstrapState.openExistingSsss) {
            await bootstrap.newSsssKey!
                .unlock(keyOrPassphrase: passphraseOuverture);
            await bootstrap.openExistingSsss();
          } else if (state == BootstrapState.askNewSsss) {
            await bootstrap.newSsss(passphraseCible);
            cleCreee = bootstrap.newSsssKey?.recoveryKey;
            await CleANoter.marquer(client.userID);
            idCree = bootstrap.newSsssKey?.keyId;
          } else if (state == BootstrapState.askWipeCrossSigning) {
            await bootstrap.wipeCrossSigning(toutEffacer);
          } else if (state == BootstrapState.askSetupCrossSigning) {
            await bootstrap.askSetupCrossSigning(
              setupMasterKey: true,
              setupSelfSigningKey: true,
              setupUserSigningKey: true,
            );
          } else if (state == BootstrapState.askWipeOnlineKeyBackup) {
            bootstrap.wipeOnlineKeyBackup(toutEffacer);
          } else if (state == BootstrapState.askSetupOnlineKeyBackup) {
            await bootstrap.askSetupOnlineKeyBackup(true);
          } else if (state == BootstrapState.done) {
            if (!completer.isCompleted) {
              completer.complete(cleCreee);
            }
          } else if (state == BootstrapState.error) {
            if (!completer.isCompleted) {
              completer.completeError(Exception('Bootstrap E2E échoué'));
            }
          }
        } catch (e) {
          if (!completer.isCompleted) completer.completeError(e);
        }
      },
    );

    try {
      final recoveryKey = await completer.future.timeout(delai);

      // Auto-vérifier cet appareil via le cross-signing.
      try {
        if (crossSigning.enabled && await crossSigning.isCached()) {
          await crossSigning.selfSign(passphrase: passphraseCible);
        }
      } catch (e) {
        debugPrint('Matrix: self-sign échoué: $e');
      }
      return recoveryKey;
    } catch (e) {
      // Le SDK ne met la clé par défaut qu'après l'avoir créée : avant cela,
      // elle n'ouvre rien.
      if (!cleMalgreLEchec ||
          cleCreee == null ||
          encryption.ssss.defaultKeyId != idCree) {
        rethrow;
      }
      debugPrint('E2E: mise en place interrompue, clé gardée: $e');
      return cleCreee;
    } finally {
      await uiaSub.cancel();
    }
  }

  // ============================================
  // Profil et sessions du compte
  // ============================================

  /// Change le nom affiché du compte côté Matrix.
  ///
  /// Dans l'app, les noms viennent de Supabase ; celui-ci est pourtant à tenir
  /// à jour, car c'est le seul que voient les **bots** : la gateway et le
  /// plugin Maubot résolvent les auteurs d'un fil par
  /// `/profile/{mxid}/displayname` pour donner le contexte au modèle. Sans
  /// cette copie, un utilisateur renommé resterait un `@u_<uuid>` illisible
  /// dans les conversations de groupe.
  Future<void> definirNomAffiche(String nom) async {
    final client = _client;
    final userId = client?.userID;
    if (client == null || userId == null) return;
    await client.setProfileField(userId, 'displayname', {'displayname': nom});
  }

  /// Identifiant de la session courante, pour la distinguer des autres.
  String? get appareilCourant => _client?.deviceID;

  /// Clés d'un appareil du compte, d'où se lit son état de vérification.
  ///
  /// Rend null tant que le SDK n'a pas chargé les clés de l'utilisateur, ce qui
  /// arrive juste après le démarrage : l'appelant affiche alors « inconnu »
  /// plutôt que « non vérifié », qui serait un mensonge.
  DeviceKeys? clesAppareil(String deviceId) {
    final client = _client;
    final moi = client?.userID;
    if (client == null || moi == null) return null;
    return client.userDeviceKeys[moi]?.deviceKeys[deviceId];
  }

  /// Demande la vérification d'un de nos appareils.
  ///
  /// Les deux côtés compareront une suite d'emojis. C'est le seul moment où
  /// l'on établit qu'un appareil est bien le nôtre : sans cela, le chiffrement
  /// garantit que personne d'autre que « les appareils du compte » ne lit, sans
  /// jamais dire qui ils sont.
  Future<KeyVerification?> verifierAppareil(String deviceId) async {
    final cles = clesAppareil(deviceId);
    if (cles == null) return null;
    return cles.startVerification();
  }

  /// Vrai tant que cette session n'a été confirmée par aucun autre appareil.
  ///
  /// C'est la question que le SDK se pose avant d'aller chercher quoi que ce
  /// soit dans la sauvegarde de clés en ligne (`isUnknownSession`) : tant
  /// qu'elle est vraie, il ne demande rien, et **tous** les messages restent
  /// illisibles, même ceux dont la clé dort sur le serveur.
  ///
  /// Rend faux tant que les clés du compte ne sont pas chargées : on ne
  /// dérange pas un autre appareil sur une question à laquelle on ne sait pas
  /// encore répondre.
  bool get sessionAConfirmer {
    final client = _client;
    final moi = client?.userID;
    final ici = client?.deviceID;
    if (client == null || moi == null || ici == null) return false;
    if (!client.encryptionEnabled) return false;
    final miennes = client.userDeviceKeys[moi];
    final celleci = miennes?.deviceKeys[ici];
    if (miennes == null || celleci == null) return false;
    if (celleci.signed) return false;
    // Personne à qui demander : une première session n'a pas d'aîné.
    return miennes.deviceKeys.keys.any((id) => id != ici);
  }

  /// Une seule demande par lancement : refusée ou interrompue, elle se
  /// represente à la prochaine ouverture de l'application, pas en boucle.
  bool _confirmationDemandee = false;

  /// Demande aux autres appareils du compte de confirmer cette session.
  ///
  /// Une session ouverte par QR n'a jamais vu le mot de passe, qui est aussi
  /// la phrase secrète du coffre SSSS : elle ne peut donc pas l'ouvrir seule,
  /// reste non signée, et n'a accès à aucune clé de l'historique. La
  /// confirmation par un appareil déjà connu est la seule façon d'en sortir
  /// sans redemander le mot de passe : une fois l'échange terminé, le SDK
  /// réclame les secrets à l'appareil qui a confirmé (clés de cross-signing et
  /// clé de la sauvegarde), et les anciens messages redeviennent lisibles.
  ///
  /// La demande vise **un** appareil, le plus récemment actif, et non tous les
  /// siens à la fois. La diffusion (`deviceId: '*'`) existe dans le SDK mais
  /// ne sert à rien ici : elle ne retient que les appareils dont la chaîne de
  /// signatures se valide (`hasValidSignatureChain`), or une session qui n'a
  /// pas ouvert le coffre n'en valide aucune. La liste filtrée était donc
  /// vide, la demande ne partait à personne sans la moindre erreur, et
  /// l'écran attendait indéfiniment une réponse que rien n'avait demandée.
  Future<KeyVerification?> demanderConfirmationDeSession() async {
    if (_confirmationDemandee || !sessionAConfirmer) return null;
    // Ouverte par QR : le téléphone vient de lui-même, on lui laisse le temps.
    if (_client?.deviceID == _idParQr &&
        attendLeTelephone(const Duration(seconds: 30))) {
      return null;
    }
    // Une session qui détient les clés de signature du compte (coffre ouvert
    // par le mot de passe) se signe seule : elle n'a rien à demander, même si
    // sa signature n'est pas encore revenue du serveur.
    if (await _client?.encryption?.crossSigning.isCached() ?? false) {
      return null;
    }
    final ici = _client?.deviceID;
    if (ici == null) return null;

    // `appareils()` rend la liste du plus récemment vu au plus ancien : c'est
    // la meilleure approximation de « celui qu'il a sous la main ».
    for (final appareil in await appareils()) {
      if (appareil.deviceId == ici) continue;
      final cles = clesAppareil(appareil.deviceId);
      if (cles == null) continue;
      _confirmationDemandee = true;
      return cles.startVerification();
    }
    return null;
  }

  /// Demandes de vérification reçues des autres appareils du compte.
  ///
  /// Un flux à nous, et non celui du SDK relayé tel quel : l'interface s'y
  /// abonne au démarrage, alors qu'aucun client Matrix n'existe encore. Rendre
  /// le flux du client donnait `null` à ce moment-là, l'abonnement n'était
  /// jamais créé, et aucune demande n'arrivait jamais. Vu à l'essai, avec un
  /// autre client qui demandait dans le vide.
  final _demandesVerification = StreamController<KeyVerification>.broadcast();

  Stream<KeyVerification> get demandesDeVerification =>
      _demandesVerification.stream;

  StreamSubscription<KeyVerification>? _relaisVerification;

  /// Rebranche le relais sur le client courant.
  ///
  /// Appelé à chaque fois qu'un client naît : après un logout, c'est un
  /// nouveau client, et l'ancien abonnement ne dirait plus rien.
  void _brancherVerifications() {
    unawaited(_relaisVerification?.cancel());
    _relaisVerification = _client?.onKeyVerificationRequest.stream
        .listen(_demandesVerification.add);
  }

  /// Sessions ouvertes sur le compte, la plus récemment vue en tête.
  Future<List<Device>> appareils() async {
    final liste = await _client?.getDevices() ?? [];
    return liste
      ..sort((a, b) => (b.lastSeenTs ?? 0).compareTo(a.lastSeenTs ?? 0));
  }

  /// Change le mot de passe Matrix sans fermer les sessions ouvertes : celles
  /// des appareils gardés continuent.
  Future<void> changerMotDePasse(String ancien, String nouveau) async {
    await _client!.changePassword(
      nouveau,
      oldPassword: ancien,
      logoutDevices: false,
    );
  }

  /// Ferme une session à distance.
  ///
  /// Le serveur protège cette opération par une ré-authentification (UIA). On
  /// y répond avec le mot de passe Matrix, aléatoire et gardé dans le secure
  /// storage : l'utilisateur ne l'a jamais vu et n'a donc rien à retaper.
  Future<void> fermerAppareil(String deviceId, String motDePasseMatrix) async {
    final client = _client;
    final localpart = client?.userID?.localpart;
    if (client == null || localpart == null) return;

    final uiaSub = client.onUiaRequest.stream.listen((uia) async {
      if (uia.state != UiaRequestState.waitForUser ||
          !uia.nextStages.contains(AuthenticationTypes.password)) {
        return;
      }
      await uia.completeStage(
        AuthenticationPassword(
          session: uia.session,
          password: motDePasseMatrix,
          identifier: AuthenticationUserIdentifier(user: localpart),
        ),
      );
    });

    try {
      await client.uiaRequestBackground(
        (auth) => client.deleteDevice(DeviceId(deviceId), auth: auth),
      );
    } finally {
      await uiaSub.cancel();
    }
  }

  // ============================================
  // Modération : bloquer et signaler
  // ============================================

  /// Utilisateurs bloqués par le compte.
  ///
  /// La liste vit dans les données de compte Matrix (`m.ignored_user_list`) :
  /// elle suit l'utilisateur d'un appareil à l'autre, et c'est le serveur qui
  /// filtre, donc rien n'arrive plus de leur part.
  List<String> get utilisateursBloques => _client?.ignoredUsers ?? const [];

  /// Bloque un utilisateur : ses messages cessent d'arriver, et les
  /// conversations en tête-à-tête avec lui sont quittées.
  ///
  /// Le SDK vide aussi les messages déjà reçus de cette personne : c'est
  /// exactement ce qu'on attend d'un blocage après un harcèlement.
  Future<void> bloquerUtilisateur(String mxid) async {
    await _client?.ignoreUser(UserId(mxid));
  }

  Future<void> debloquerUtilisateur(String mxid) async {
    await _client?.unignoreUser(UserId(mxid));
  }

  /// Accepte une demande. Un tête-à-tête entre alors dans `m.direct`, et les
  /// invitations suivantes de la même personne passeront d'office.
  Future<void> accepterDemande(Room room) async {
    // `join` du SDK inscrit déjà un tête-à-tête dans `m.direct` avant de
    // rejoindre. Il attend aussi que la synchronisation confirme : sans
    // cela, le SDK tient encore le salon pour « invité », et l'écran de
    // conversation, ouvert dans la foulée, renvoyait aussitôt à l'accueil
    // (essai du 2026-09-28). Borné : passé ce délai, la conversation s'ouvre
    // au pire un peu tôt, jamais bloquée.
    await room
        .join(waitForSync: true)
        .timeout(const Duration(seconds: 10), onTimeout: () {});
  }

  /// Refuse sans rien dire : l'autre voit seulement l'invitation déclinée,
  /// comme sur n'importe quel client Matrix.
  Future<void> refuserDemande(Room room) async {
    await room.leave();
    await room.forget();
  }

  /// Refuse et bloque.
  ///
  /// Le blocage d'abord, et lui seul : `ignoreUser` du SDK décline déjà les
  /// invitations de la personne, puis écrit la liste de blocage. Refuser
  /// avant (quitter puis oublier le salon) le faisait quitter une seconde
  /// fois un salon oublié, attendre une confirmation qui ne viendra jamais,
  /// et la liste n'était jamais écrite (essai du 2026-09-28).
  Future<void> bloquerDemande(Room room) async {
    final inviteur = inviteurDe(room);
    if (inviteur == null) return refuserDemande(room);
    await bloquerUtilisateur(inviteur);
    try {
      await room.forget();
    } catch (_) {
      // Déjà oublié, ou serveur injoignable : le blocage, lui, est fait.
    }
  }

  /// Signale un message à l'administrateur du serveur.
  ///
  /// Le contenu du signalement n'est pas lisible par le serveur dans une
  /// conversation chiffrée : seuls l'identifiant du message, la room et le
  /// motif saisi lui parviennent. C'est peu, mais c'est ce que permet un
  /// service qui ne lit pas les messages, et cela suffit à agir sur un compte.
  Future<void> signalerMessage(
    String roomId,
    String eventId, {
    required String motif,
  }) async {
    await _client?.reportEvent(RoomId(roomId), EventId(eventId), reason: motif);
  }

  /// Efface les fichiers des envois en attente, gardés en clair à côté de la
  /// base : la vidange de celle-ci les laissait sur le disque.
  Future<void> effacerEnvois() async {
    final base = _client?.database;
    if (base is BaseRempart) await base.garderSeulement(const {});
  }

  /// Déconnexion
  Future<void> logout() async {
    // Ce qui est au compte qui part et vit hors de la base : ses agents,
    // acceptés d'office, et son choix d'envoyer les photos reçues à la galerie.
    _mesBots = const {};
    _mesBotsCharges = false;
    await EnregistrementPhotos.instance.desactiver();
    final client = _client;
    if (client == null || !client.isLogged()) return;
    await client.logout();
  }

  /// Dispose le service
  Future<void> dispose() async {
    await _relaisVerification?.cancel();
    await _demandesVerification.close();
    await _client?.dispose();
    _client = null;
    _isInitialized = false;
  }

  // ============================================
  // Gestion des Rooms (Conversations)
  // ============================================

  /// Liste des rooms jointes
  List<Room> get rooms => _client?.rooms ?? [];

  /// Ce compte sait-il lire un salon chiffré, autrement dit a-t-il des clés ?
  ///
  /// La question ne se pose que pour les bots, et ils ne se valent pas : un
  /// agent qui tient son propre appareil Matrix déchiffre comme n'importe quel
  /// membre, tandis qu'un bot piloté par la passerelle n'a aucune clé et ne
  /// verrait que du charabia. Faute de les distinguer, on interdisait les deux,
  /// ce qui privait de groupe chiffré des agents parfaitement capables d'y lire.
  ///
  /// L'appel interroge le serveur plutôt que le cache `userDeviceKeys` : ce
  /// cache ne se remplit que pour les comptes avec qui un salon chiffré est
  /// déjà partagé, donc jamais pour un bot qu'on s'apprête tout juste à
  /// inviter. On y lirait un « pas de clés » systématique.
  ///
  /// Rend faux si le serveur ne répond pas : avertir à tort coûte un dialogue,
  /// promettre à tort coûte un bot muet dans un groupe.
  Future<bool> saitDechiffrer(String mxid) async {
    final client = _client;
    if (client == null) return false;
    try {
      final reponse = await client.queryKeys({mxid: []}, timeout: 10000);
      return reponse.deviceKeys?[mxid]?.isNotEmpty ?? false;
    } catch (e) {
      debugPrint('MatrixService: clés de $mxid indisponibles ($e)');
      return false;
    }
  }

  /// Crée une conversation directe.
  ///
  /// Chiffrée E2E par défaut (chat "sécurisé"). Le futur chemin "avec bot"
  /// passera `encrypted: false` (voir décision de conception E2E/bots).
  Future<String> createDirectChat(String userId,
      {bool encrypted = true}) async {
    // Chercher nous-mêmes avant de créer. `startDirectChat` ne consulte que
    // l'account data `m.direct`, qui peut ne pas mentionner une room ouverte
    // par le contact : on repartirait alors sur une création alors qu'un fil
    // existe déjà.
    final existant = await trouverChatDirect(userId);
    if (existant != null) {
      if (existant.membership == Membership.invite) {
        await existant.join();
      }
      // Réparer l'account data au passage, sinon le SDK recommencerait à la
      // prochaine ouverture.
      if (existant.directChatMatrixID != userId) {
        try {
          await existant.addToDirectChat(UserId(userId));
        } catch (e) {
          debugPrint('MatrixService: m.direct non mis à jour ($e)');
        }
      }
      return existant.id;
    }

    // `skipExistingChat` : le SDK reprendrait lui aussi une room listée dans
    // `m.direct` en ne regardant QUE notre propre appartenance, et
    // ressusciterait ainsi la room morte qu'on vient justement d'écarter.
    return _client!.startDirectChat(
      UserId(userId),
      enableEncryption: encrypted,
      skipExistingChat: true,
    );
  }

  /// Tête-à-tête déjà ouvert avec ce contact, s'il en existe un.
  ///
  /// Balaie toutes les rooms, y compris celles où l'on n'est encore
  /// qu'invité : c'est le cas quand le contact a pris l'initiative, et créer
  /// un second fil à ce moment-là est précisément ce qui fabrique les
  /// doublons.
  ///
  /// Une room que le CONTACT a quittée est écartée : y écrire ne parvient à
  /// personne, en silence, alors que notre propre appartenance donne le change
  /// (voir [contactAtteignable]).
  ///
  /// Si plusieurs conviennent (collision de création), renvoie toujours la
  /// même, celle que l'app considère comme canonique.
  Future<Room?> trouverChatDirect(String userId) async {
    final client = _client;
    if (client == null) return null;

    final candidats = client.rooms
        .where(
          (room) =>
              (room.membership == Membership.join ||
                  room.membership == Membership.invite) &&
              room.otherUserMxid == userId,
        )
        .toList()
      ..sort(comparerChatsDirects);

    for (final room in candidats) {
      if (await _contactEncoreLa(room, userId)) return room;
    }
    return null;
  }

  /// Appartenance du contact dans cette room, demandée au serveur si l'état
  /// local ne la porte pas.
  ///
  /// `requestProfile: false` volontairement : seule l'appartenance nous
  /// intéresse, et la recherche de profil du SDK fabriquerait un membre
  /// « parti » pour un inconnu, ce qui transformerait une simple ignorance en
  /// faux départ.
  Future<bool> _contactEncoreLa(Room room, String userId) async {
    try {
      final membre = await room.requestUser(
        UserId(userId),
        ignoreErrors: true,
        requestProfile: false,
      );
      return contactAtteignable(membre?.membership);
    } catch (e) {
      debugPrint('MatrixService: appartenance de $userId inconnue ($e)');
      return true;
    }
  }

  /// Crée un groupe.
  ///
  /// Chiffré E2E par défaut pour les groupes privés (chat "sécurisé").
  ///
  /// Le chiffrement fait partie de l'état INITIAL du salon, et non d'un
  /// second appel : le salon naît chiffré, sans instant où il existerait en
  /// clair, invités compris. Si le chiffrement ne tourne pas sur l'appareil,
  /// on refuse de créer le groupe plutôt que de le créer en clair : c'est ce
  /// que faisait l'ancien code, sans prévenir personne.
  Future<String> createGroup({
    required String name,
    List<String>? inviteUserIds,
    String? topic,
    bool isPublic = false,
    bool encrypted = true,
  }) async {
    final chiffre = encrypted && !isPublic;
    if (chiffre && !_client!.encryptionEnabled) {
      throw ChiffrementIndisponible();
    }
    return _client!.createRoom(
      name: name,
      topic: topic,
      invite: inviteUserIds?.map(UserId.new).toList(),
      preset:
          isPublic ? CreateRoomPreset.publicChat : CreateRoomPreset.privateChat,
      visibility: isPublic ? Visibility.public : Visibility.private,
      initialState: [
        if (chiffre)
          StateEvent(
            type: EventTypes.Encryption,
            content: {
              'algorithm': Client.supportedGroupEncryptionAlgorithms.first,
            },
          ),
      ],
    );
  }

  /// Rejoint une room par ID ou alias
  Future<String> joinRoom(String roomIdOrAlias) async {
    final roomId = await _client!.joinRoom(roomIdOrAlias);
    return roomId;
  }

  /// Quitte une room
  Future<void> leaveRoom(String roomId) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room != null) {
      await room.leave();
      // Forcer la suppression de la room du cache local
      await room.forget();
      // Forcer une sync pour mettre à jour la liste des rooms
      await syncNow();
    }
  }

  /// Force une synchronisation avec le serveur
  Future<void> syncNow() async {
    if (_client == null || !_client!.isLogged()) return;

    // Attendre la prochaine synchronisation
    try {
      await _client!.oneShotSync();
    } catch (e) {
      debugPrint('Erreur sync: $e');
    }
  }

  /// Réagit à un message, ou retire sa réaction si on l'avait déjà mise.
  ///
  /// Une réaction par personne (`planReaction`) : choisir un autre symbole
  /// remplace le précédent. Le nouveau part AVANT le retrait de l'ancien : si
  /// le réseau lâche entre les deux, il reste deux réactions plutôt qu'aucune.
  ///
  /// Les réactions ne sont pas décoratives ici : un agent qui propose « ✅ pour
  /// approuver » attend exactement cet événement, et sans elles il faut lui
  /// répondre en tapant une commande.
  Future<void> basculerReaction(
    String roomId,
    Event message,
    String symbole,
    Timeline? timeline,
  ) async {
    final client = _client;
    final room = client?.getRoomById(RoomId(roomId));
    if (client == null || room == null) return;

    final plan = planReaction(
      timeline == null
          ? const {}
          : mesReactions(message, timeline, client.userID),
      symbole,
    );
    if (plan.envoyer) await room.sendReaction(message.eventId, symbole);
    for (final id in plan.retirer) {
      await room.redactEvent(EventId(id));
    }
  }

  /// Mes réactions à ce message : identifiant de l'événement vers symbole.
  static Map<String, String> mesReactions(
    Event message,
    Timeline timeline,
    String? moi,
  ) =>
      {
        for (final reaction
            in message.aggregatedEvents(timeline, RelationshipTypes.reaction))
          if (reaction.senderId == moi && !reaction.redacted)
            if (reaction.content.tryGetMap<String, Object?>('m.relates_to')?[
                'key'] case final String symbole)
              reaction.eventId: symbole,
      };

  /// Réactions d'un message, regroupées par symbole et rangées par ordre
  /// d'apparition (voir `regrouperReactions`).
  static List<ReactionGroupee> reactionsDe(
    Event message,
    Timeline timeline,
    String? moi,
  ) =>
      regrouperReactions(
        message.aggregatedEvents(timeline, RelationshipTypes.reaction).map(
              (reaction) => (
                expediteur: reaction.senderId,
                symbole: reaction.content
                        .tryGetMap<String, Object?>('m.relates_to')?['key']
                    as String?,
                retiree: reaction.redacted,
              ),
            ),
        moi,
      );

  /// Invite un utilisateur dans une room
  Future<void> inviteToRoom(String roomId, String userId) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room != null) {
      await room.invite(UserId(userId));
    }
  }

  /// Relève les médias hébergés par une room : pièces jointes et avatar.
  ///
  /// Se fait forcément côté client : dans une room chiffrée, l'URL `mxc` d'une
  /// pièce jointe est à l'intérieur du message chiffré, donc illisible pour le
  /// serveur. Seul un client qui déchiffre le fil peut dresser cette liste.
  ///
  /// L'historique est remonté par tranches, avec une borne : un très vieux
  /// groupe ne doit pas bloquer la suppression pendant des minutes.
  Future<List<String>> mediasDuGroupe(String roomId,
      {int maxPages = 10}) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return const [];

    final medias = <String>{};
    final avatar = room.avatarUri;
    if (avatar != null) medias.add(avatar.toString());

    try {
      final timeline = await room.getTimeline();
      var pages = 0;
      while (timeline.canRequestHistory && pages < maxPages) {
        await timeline.requestHistory(historyCount: 100);
        pages++;
      }
      void ajouter(Object? valeur) {
        if (valeur is String && valeur.startsWith('mxc://')) medias.add(valeur);
      }

      for (final event in timeline.events) {
        if (event.type != EventTypes.Message) continue;
        final contenu = event.content;
        // Chiffré, l'URL n'est pas où on l'attend : la pièce jointe passe par
        // `file.url` (avec ses clés de déchiffrement) au lieu de `url`. Ne
        // lire que `url` renvoyait une liste vide sur toute room chiffrée,
        // c'est-à-dire précisément celles qu'on veut nettoyer.
        ajouter(contenu['url']);
        final fichier = contenu['file'];
        if (fichier is Map) ajouter(fichier['url']);

        final info = contenu['info'];
        if (info is Map) {
          ajouter(info['thumbnail_url']);
          final vignette = info['thumbnail_file'];
          if (vignette is Map) ajouter(vignette['url']);
        }
      }
      timeline.cancelSubscriptions();
    } catch (e) {
      // Historique illisible : mieux vaut supprimer le groupe sans nettoyer
      // les médias que de bloquer la suppression.
      debugPrint('MatrixService: médias du groupe illisibles ($e)');
    }
    return medias.toList();
  }

  /// Supprime un groupe pour tout le monde.
  ///
  /// Matrix ne sait pas détruire une room : la seule suppression qui ait un
  /// sens côté utilisateur est de renvoyer tous les membres puis de partir,
  /// comme le fait Telegram. La room continue d'exister côté serveur, mais
  /// plus personne n'y est.
  ///
  /// Renvoie les membres qui n'ont pas pu être retirés (droits égaux aux
  /// siens) : l'appelant doit le dire, sinon la suppression semblerait totale.
  Future<List<String>> supprimerGroupe(String roomId) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return const [];

    final restants = <String>[];
    for (final membre in room.getParticipants()) {
      if (membre.id == _client!.userID) continue;
      if (membre.membership != Membership.join &&
          membre.membership != Membership.invite) {
        continue;
      }
      try {
        await room.kick(membre.id);
      } catch (e) {
        debugPrint('MatrixService: ${membre.id} non retiré ($e)');
        restants.add(membre.id);
      }
    }

    await leaveRoom(roomId);
    return restants;
  }

  /// Renomme une room (nom affiché du groupe).
  Future<void> renommerRoom(String roomId, String nom) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room != null) await room.setName(nom);
  }

  /// Change le sujet d'une room.
  Future<void> changerSujetRoom(String roomId, String sujet) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room != null) await room.setDescription(sujet);
  }

  /// Change l'avatar d'une room. `null` retire la photo.
  Future<void> changerAvatarRoom(String roomId, MatrixFile? fichier) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return;
    await room.setAvatar(fichier == null ? null : await _sansTraces(fichier));
  }

  /// Change le niveau de pouvoir d'un membre (100 = administrateur, 0 = membre).
  Future<void> changerNiveauPouvoir(
    String roomId,
    String userId,
    int niveau,
  ) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room != null) await room.setPower(UserId(userId), niveau);
  }

  /// Expulse un utilisateur d'une room
  Future<void> kickFromRoom(String roomId, String userId) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room != null) {
      await room.kick(UserId(userId));
    }
  }

  // ============================================
  // Gestion des Messages
  // ============================================

  /// Envoie un message texte
  Future<String?> sendTextMessage(String roomId, String message) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return null;

    // parseCommands: false -> les messages commençant par « / » (ex. /ping vers
    // un bot) sont envoyés littéralement, pas interprétés comme commandes client.
    final eventId = await room.sendTextEvent(message, parseCommands: false);
    return eventId;
  }

  /// Arrête un média avant son téléversement si le salon est chiffré et que
  /// le chiffrement ne tourne pas sur l'appareil.
  ///
  /// `ClientRempart` bloque le message, mais trop tard pour un média : le SDK
  /// téléverse le fichier d'abord, et le téléverserait EN CLAIR faute de
  /// chiffrement. Le serveur garderait alors la photo lisible, même si le
  /// message qui la décrit n'est jamais parti.
  void _exigerChiffrement(Room room) {
    if (room.encrypted && !room.client.encryptionEnabled) {
      throw ChiffrementIndisponible();
    }
  }

  /// Répond à un bouton d'agent : la valeur part, le libellé s'affiche.
  ///
  /// L'agent attend exactement sa valeur (« !cancel ») : c'est donc elle qui
  /// occupe le corps du message, seul champ que lisent la passerelle et les
  /// autres clients. Le libellé voyage à côté, dans un champ à nous, et
  /// Rempart l'affiche à sa place : l'utilisateur relit alors son geste
  /// (« ❌ Annuler ») plutôt qu'une commande qu'il n'a pas tapée.
  ///
  /// Sur Element, le message reste « !cancel », ce qui est correct : c'est
  /// bien ce qui a été envoyé.
  Future<String?> repondreParBouton({
    required String roomId,
    required String valeur,
    required String libelle,
    String? questionId,
  }) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return null;
    // `sendEvent` et non `sendTextEvent` : le second ne sait pas porter de
    // champ supplémentaire. Il évite au passage l'interprétation des
    // commandes, or les valeurs commencent souvent par « ! » ou « / ».
    return room.sendEvent(
      contenuReponseBouton(
        valeur: valeur,
        libelle: libelle,
        questionId: questionId,
      ),
    );
  }

  /// Taille maximale d'un envoi, telle que le serveur l'annonce.
  ///
  /// Null si le serveur ne la dit pas : on laisse alors tenter plutôt que
  /// d'interdire au hasard. Le chiffre est demandé au serveur et non fixé
  /// ici : il dépend de la configuration de Synapse et du proxy devant lui.
  Future<int?> limiteEnvoi() async {
    final client = _client;
    if (client == null) return null;
    try {
      return (await client.getConfig()).mUploadSize;
    } catch (e) {
      debugPrint("MatrixService: limite d'envoi inconnue ($e)");
      return null;
    }
  }

  /// Envoie un message vocal.
  ///
  /// `MatrixAudioFile` pose `m.audio` et la durée dans `info`, ce que les
  /// autres clients Matrix savent lire. Le SDK chiffre le média de lui-même
  /// quand la room l'est, comme pour une image.
  Future<String?> envoyerVocal({
    required String roomId,
    required Uint8List octets,
    required int secondes,
    List<int> formeOnde = const [],
    String mimeType = 'audio/mp4',
    String nom = 'message vocal.m4a',
  }) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return null;
    _exigerChiffrement(room);

    return _envoyerMedia(
      room,
      MatrixAudioFile(
        bytes: octets,
        name: nom,
        mimeType: mimeType,
        // En millisecondes : `info.duration` suit cette unité, et l'afficher
        // en secondes donnerait des vocaux d'une heure.
        duration: secondes * 1000,
      ),
      // Marque le message comme vocal plutôt que comme simple pièce jointe
      // audio (MSC3245). Element s'en sert pour dessiner une bulle de vocal ;
      // les clients qui l'ignorent affichent un fichier audio ordinaire, ce
      // qui reste lisible.
      //
      // `room.sendAudioEvent` du SDK ferait presque la même chose, mais omet
      // ce marqueur : le vocal y arriverait comme une pièce jointe.
      //
      // La silhouette (MSC3246) voyage avec le message : la recalculer à la
      // lecture obligerait chaque destinataire à décompresser l'audio entier.
      extra: {
        'org.matrix.msc3245.voice': const <String, dynamic>{},
        'org.matrix.msc1767.audio': <String, dynamic>{
          'duration': secondes * 1000,
          if (formeOnde.isNotEmpty) 'waveform': formeOnde,
        },
      },
    );
  }

  /// Envoie un fichier
  /// Envoie un fichier, avec une légende facultative.
  ///
  /// [albumId] réunit plusieurs médias d'un même envoi : Matrix n'a pas
  /// d'album, la marque est donc à nous, et les autres clients l'ignorent.
  ///
  /// La légende suit la convention Matrix : `body` porte le texte et
  /// `filename` le vrai nom du fichier. Sans légende, le SDK met le nom dans
  /// les deux, ce qui reste correct.
  Future<String?> sendFile({
    required String roomId,
    required MatrixFile file,
    String? caption,
    String? albumId,
    void Function(int envoyes, int total)? progression,
  }) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return null;
    _exigerChiffrement(room);

    final texte = caption?.trim() ?? '';
    final extra = <String, dynamic>{
      if (texte.isNotEmpty) 'body': texte,
      if (albumId != null) 'fr.rempart.album': {'id': albumId},
    };
    final txid = room.client.generateUniqueTransactionId();
    if (file is FichierSurDisque) {
      final Event message;
      try {
        message = await _poserEnAttente(
          room,
          txid,
          await _televerserEnFlux(room, file, extra, progression),
        );
      } catch (e) {
        if (!estUnePanneReseau(e)) rethrow;
        _enFile(await _poserFichierEnFlux(room, txid, file, extra));
        return txid;
      }
      _enFile(message);
      return txid;
    }
    final (aEnvoyer, vignette) = await _preparerMedia(file);
    return _envoyerMedia(room, aEnvoyer, vignette: vignette, extra: extra);
  }

  /// Pose la bulle d'un média puis le confie à la file du salon : la main
  /// revient dès que la bulle est là, avec son horloge. Hors ligne, l'envoi
  /// attend le réseau jusqu'à une semaine (`delaiEnvoi`), et ni la barre de
  /// saisie ni le bandeau d'envoi ne doivent l'attendre avec lui.
  Future<String> _envoyerMedia(
    Room room,
    MatrixFile fichier, {
    MatrixImageFile? vignette,
    Map<String, dynamic> extra = const {},
  }) async {
    final txid = room.client.generateUniqueTransactionId();
    _enFile(await _poserMedia(room, txid, fichier, vignette, extra));
    return txid;
  }

  /// Envoie plusieurs médias choisis ensemble, d'un bloc.
  ///
  /// Chacun était téléversé PUIS annoncé, l'un après l'autre : le contact
  /// recevait les photos une à une, au rythme des téléversements, et avait
  /// le temps de commenter la première avant que la dernière n'arrive
  /// (relevé le 2026-10-20). Tout est désormais téléversé d'abord, en série
  /// (le serveur refuse quinze envois simultanés), et les messages partent
  /// ensuite à la suite, une fraction de seconde chacun : le contact les
  /// reçoit ensemble, déjà réunis en album (`fr.rempart.album`).
  ///
  /// La légende n'accompagne que le premier : répétée, elle donnerait quinze
  /// fois le même texte. [auFil] reçoit le nombre de médias prêts, pour le
  /// bandeau d'envoi. Un échec arrête la préparation ; ce qui était prêt part
  /// quand même, puis [EnvoiInterrompu] dit combien et pourquoi.
  Future<int> envoyerAlbum({
    required String roomId,
    required List<MatrixFile> fichiers,
    String? legende,
    void Function(int prets)? auFil,
    void Function(int envoyes, int total)? progression,
  }) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return 0;
    _exigerChiffrement(room);

    final albumId = 'alb_${DateTime.now().microsecondsSinceEpoch}';
    final texte = legende?.trim() ?? '';
    final prets = <Event>[];
    var horsLigne = false;
    Object? panne;
    for (final fichier in fichiers) {
      try {
        final txid = room.client.generateUniqueTransactionId();
        final extra = {
          if (prets.isEmpty && texte.isNotEmpty) 'body': texte,
          'fr.rempart.album': {'id': albumId},
        };
        // Une fois le réseau perdu, les suivants ne tentent plus rien :
        // leur bulle se pose en attente, et la file du salon les enverra.
        if (fichier is FichierSurDisque) {
          prets.add(
            await _horsLigneSinon(
              () async => _poserEnAttente(
                room,
                txid,
                await _televerserEnFlux(room, fichier, extra, progression),
              ),
              () => _poserFichierEnFlux(room, txid, fichier, extra),
              dejaHorsLigne: horsLigne,
              siHorsLigne: () => horsLigne = true,
            ),
          );
        } else {
          final (media, vignette) = await _preparerMedia(fichier);
          prets.add(
            await _horsLigneSinon(
              () async => _poserEnAttente(
                room,
                txid,
                await _televerser(room, media, vignette, txid, extra),
              ),
              () => _poserMedia(room, txid, media, vignette, extra),
              dejaHorsLigne: horsLigne,
              siHorsLigne: () => horsLigne = true,
            ),
          );
        }
        auFil?.call(prets.length);
      } catch (e) {
        panne = e;
        break;
      }
    }

    // Les annonces partent ensuite, à la suite et dans l'ordre du choix (la
    // mosaïque suit l'ordre du fil) : le contact les reçoit ensemble. Un
    // message refusé reste dans la conversation, marqué en échec, avec
    // « Réessayer ».
    prets.forEach(_enFile);
    if (panne != null) throw EnvoiInterrompu(prets.length, panne);
    return prets.length;
  }

  /// [enLigne], ou [enAttente] si le réseau manque : déjà perdu
  /// ([dejaHorsLigne]) ou perdu pendant [enLigne], ce que [siHorsLigne] note.
  /// Un refus du serveur, lui, remonte tel quel.
  Future<Event> _horsLigneSinon(
    Future<Event> Function() enLigne,
    Future<Event> Function() enAttente, {
    required bool dejaHorsLigne,
    required void Function() siHorsLigne,
  }) async {
    if (!dejaHorsLigne) {
      try {
        return await enLigne();
      } catch (e) {
        if (!estUnePanneReseau(e)) rethrow;
        siHorsLigne();
      }
    }
    return enAttente();
  }

  /// Chiffre et téléverse un média et sa vignette, puis rend le message qui
  /// l'annoncera, sans l'envoyer. Mêmes étapes que `Room.sendFileEvent`,
  /// vignette d'une photo comprise.
  ///
  /// Comme lui, garde le fichier en clair sous la transaction [txid] : c'est
  /// ce qu'affiche l'écho du message tant qu'il part. Sans ce fichier, la
  /// bulle qui le cherchait poussait le SDK à annuler l'envoi en vidant le
  /// contenu, et la première photo d'un album est partie vide (le
  /// 2026-11-19, voir `BaseRempart`).
  Future<Map<String, dynamic>> _televerser(
    Room room,
    MatrixFile fichier,
    MatrixImageFile? vignetteFournie,
    String txid,
    Map<String, dynamic> extra,
  ) async {
    final client = room.client;
    var vignette = vignetteFournie;
    if (fichier is MatrixImageFile && vignette == null) {
      try {
        vignette = await fichier.generateThumbnail(
          nativeImplementations: client.nativeImplementations,
          customImageResizer: client.customImageResizer,
        );
        // Plus lourde que la photo, elle ne servirait à rien.
        if (vignette != null && fichier.size < vignette.size) vignette = null;
      } catch (e) {
        debugPrint('MatrixService: vignette impossible ($e)');
      }
    }

    _exigerChiffrement(room);
    final chiffrer = room.encrypted;
    final chiffre = chiffrer ? await fichier.encrypt() : null;
    final vignetteChiffree =
        chiffrer && vignette != null ? await vignette.encrypt() : null;
    final url = await _televerserAvecReprise(
        client, chiffre?.toMatrixFile() ?? fichier);
    final urlVignette = vignette == null
        ? null
        : await _televerserAvecReprise(
            client,
            vignetteChiffree?.toMatrixFile() ?? vignette,
          );
    final maintenant = DateTime.now().millisecondsSinceEpoch;
    await client.database
        .storeFile(_cacheEnvoi('file', txid), fichier.bytes, maintenant);
    if (vignette != null) {
      await client.database.storeFile(
        _cacheEnvoi('thumbnail', txid),
        vignette.bytes,
        maintenant,
      );
    }
    return contenuDuMedia(
      fichier: fichier,
      url: url,
      chiffre: chiffre,
      vignette: vignette,
      urlVignette: urlVignette,
      vignetteChiffree: vignetteChiffree,
      extra: extra,
    );
  }

  /// Un document lu sur le disque, chiffré et téléversé en flux
  /// (`televerserEnFlux`), puis le message qui l'annoncera.
  ///
  /// Un APK de 110 Mo passait par la mémoire trois ou quatre fois (lecture,
  /// chiffrement d'un bloc, copie de la requête) ; ici, un mégaoctet à la
  /// fois. Sans écho local pendant le téléversement : la bulle paraît à
  /// l'annonce, et le bandeau d'envoi montre la progression en attendant.
  /// La limite du serveur est vérifiée avant, comme le fait le SDK.
  Future<Map<String, dynamic>> _televerserEnFlux(
    Room room,
    FichierSurDisque fichier,
    Map<String, dynamic> extra,
    void Function(int envoyes, int total)? progression,
  ) async {
    final client = room.client;
    final limite = await limiteEnvoi();
    if (limite != null && fichier.size > limite) {
      throw FileTooBigMatrixException(fichier.size, limite);
    }
    _exigerChiffrement(room);
    final (url, chiffre) = await televerserEnFlux(
      serveur: client.homeserver!,
      jeton: client.accessToken!,
      fichier: fichier,
      chiffrer: room.encrypted,
      progression: progression == null
          ? null
          : (envoyes) => progression(envoyes, fichier.size),
    );
    return contenuDuMedia(
      fichier: fichier,
      url: url,
      chiffre: chiffre,
      extra: extra,
    );
  }

  /// Où le SDK cherche le fichier d'un envoi en cours (`Event._getCachedFile`).
  static Uri _cacheEnvoi(String sorte, String txid) =>
      Uri(scheme: 'cache', host: sorte, path: txid);

  /// Efface ce qu'un envoi gardait sur l'appareil : le fichier et la
  /// vignette du SDK, et la copie d'un document envoyé en flux.
  Future<void> _effacerCacheEnvoi(Client client, String txid) async {
    await client.database.deleteFile(_cacheEnvoi('file', txid));
    await client.database.deleteFile(_cacheEnvoi('thumbnail', txid));
    final base = client.database;
    if (base is BaseRempart) {
      final copie = base.fichierEnvoi('fichier', txid);
      if (await copie.exists()) await copie.delete();
    }
  }

  /// Pose dans le fil un message en attente, sans l'envoyer : la même
  /// fausse synchronisation que le SDK, sous la transaction [txid], que
  /// l'envoi réel remplacera. Rend le message posé.
  Future<Event> _poserEnAttente(
    Room room,
    String txid,
    Map<String, dynamic> contenu, {
    Map<String, dynamic> unsigned = const {},
    EventStatus statut = EventStatus.sending,
    DateTime? date,
  }) async {
    final client = room.client;
    final message = MatrixEvent(
      content: contenu,
      type: EventTypes.Message,
      eventId: EventId(txid),
      senderId: client.userID!,
      originServerTs: date ?? DateTime.now(),
      unsigned: {
        ...unsigned,
        messageSendingStatusKey: statut.intValue,
        'transaction_id': txid,
      },
    );
    await client.database.transaction(
      () => client.handleSync(
        SyncUpdate(
          nextBatch: '',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(events: [message]),
              ),
            },
          ),
        ),
      ),
    );
    return Event.fromMatrixEvent(message, room, status: statut);
  }

  /// Un média pas encore téléversé : son fichier va dans le cache d'envoi,
  /// où `Event.sendAgain` le relira, et sa bulle porte de quoi le refaire
  /// à l'identique (`extra_content`, comme `Room.sendFileEvent`).
  Future<Event> _poserMedia(
    Room room,
    String txid,
    MatrixFile fichier,
    MatrixImageFile? vignette,
    Map<String, dynamic> extra,
  ) async {
    final client = room.client;
    final maintenant = DateTime.now().millisecondsSinceEpoch;
    await client.database
        .storeFile(_cacheEnvoi('file', txid), fichier.bytes, maintenant);
    if (vignette != null) {
      await client.database
          .storeFile(_cacheEnvoi('thumbnail', txid), vignette.bytes, maintenant);
    }
    return _poserEnAttente(
      room,
      txid,
      {
        'msgtype': fichier.msgType,
        'body': fichier.name,
        'filename': fichier.name,
        'info': {
          ...fichier.info,
          if (vignette != null) 'thumbnail_info': vignette.info,
        },
        ...extra,
      },
      unsigned: {if (extra.isNotEmpty) 'extra_content': extra},
    );
  }

  /// Un document envoyé en flux, que le réseau a lâché : il est recopié à
  /// côté de la base, le sélecteur ou le partage pouvant effacer le sien, et
  /// sa bulle porte le chemin de la copie (`fr.rempart.fichier`).
  Future<Event> _poserFichierEnFlux(
    Room room,
    String txid,
    FichierSurDisque fichier,
    Map<String, dynamic> extra,
  ) async {
    final copie = (room.client.database as BaseRempart)
        .fichierEnvoi('fichier', txid);
    await copie.parent.create(recursive: true);
    await File(fichier.chemin).copy(copie.path);
    return _poserEnAttente(
      room,
      txid,
      {
        'msgtype': fichier.msgType,
        'body': fichier.name,
        'filename': fichier.name,
        'info': fichier.info,
        ...extra,
      },
      unsigned: {
        'fr.rempart.fichier': copie.path,
        if (extra.isNotEmpty) 'extra_content': extra,
      },
    );
  }

  /// La file d'envoi de chaque salon.
  final Map<String, Future<void>> _files = {};

  /// Transactions dans une file, pour qu'un double appui sur « Réessayer »
  /// ne l'envoie pas deux fois.
  final Set<String> _enFileTxid = {};

  /// Envoie [message] après ceux déjà dans la file de son salon : un à la
  /// fois, le serveur refusant quinze téléversements simultanés, et dans
  /// l'ordre où ils ont été écrits. Un refus marque le message en échec,
  /// avec « Réessayer » ; une coupure le fait attendre.
  void _enFile(Event message) {
    final txid = message.transactionId ?? message.eventId;
    if (!_enFileTxid.add(txid)) return;
    final salon = message.room.id;
    _files[salon] = (_files[salon] ?? Future<void>.value())
        .then((_) => _renvoyer(message))
        .catchError((Object e) => debugPrint('Envoi en attente : $e'))
        .whenComplete(() => _enFileTxid.remove(txid));
  }

  /// Relance un message resté en attente ou en échec (« Réessayer »).
  void renvoyer(Event message) => _enFile(message);

  Future<void> _renvoyer(Event message) async {
    final room = message.room;
    final client = room.client;
    final txid = message.transactionId ?? message.eventId;
    if ((client as ClientRempart).estAnnule(txid)) return;
    final contenu = message.content;
    Future<Event> poser(EventStatus statut) => _poserEnAttente(
          room,
          txid,
          contenu,
          unsigned: message.unsigned ?? const {},
          statut: statut,
          date: message.originServerTs,
        );

    // Un document en flux : chiffré et téléversé depuis sa copie, en
    // attendant le réseau aussi longtemps qu'il le faut.
    final copie = message.unsigned?['fr.rempart.fichier'];
    if (copie is String) {
      final extra = Map<String, dynamic>.from(
        message.unsigned?['extra_content'] as Map? ?? const {},
      );
      await poser(EventStatus.sending);
      Map<String, dynamic> aEnvoyer;
      while (true) {
        if (client.estAnnule(txid)) return;
        try {
          final fichier = File(copie);
          aEnvoyer = await _televerserEnFlux(
            room,
            FichierSurDisque(
              chemin: copie,
              taille: await fichier.length(),
              name: contenu['filename'] as String? ?? 'fichier',
              mimeType: message.attachmentMimetype,
            ),
            extra,
            null,
          );
          break;
        } catch (e) {
          if (!estUnePanneReseau(e)) {
            await poser(EventStatus.error);
            rethrow;
          }
          await Future<void>.delayed(const Duration(seconds: 10));
        }
      }
      await room.sendEvent(aEnvoyer, txid: txid);
      await _effacerCacheEnvoi(client, txid);
      return;
    }

    // Un média pas encore téléversé : le SDK le refait depuis son cache
    // (`Event.sendAgain`, qui n'accepte qu'un message en échec).
    final media = {
      MessageTypes.Image,
      MessageTypes.Video,
      MessageTypes.Audio,
      MessageTypes.File,
    }.contains(message.messageType);
    if (media && contenu['url'] == null && contenu['file'] == null) {
      // `sendAgain` téléverserait le fichier en clair : seul le message qui
      // suit serait refusé.
      try {
        _exigerChiffrement(room);
      } on ChiffrementIndisponible {
        await poser(EventStatus.error);
        rethrow;
      }
      await enEchec(message).sendAgain();
      return;
    }

    // Le reste part tel quel, sous son type : `sendAgain` enverrait une
    // réaction comme un message.
    await room.sendEvent(contenu, type: message.type, txid: txid);
    await _effacerCacheEnvoi(client, txid);
  }

  /// Relance au démarrage les messages restés en attente quand l'application
  /// s'est arrêtée : le SDK les garde en base, mais ne les renvoie pas.
  Future<void> _reprendreEnvois(Client client) async {
    final moi = client.userID;
    if (moi == null) return;
    final aGarder = <String>{};
    final aRelancer = <Event>[];
    for (final room in client.rooms) {
      final enAttente =
          await client.database.getEventList(room, onlySending: true);
      aGarder.addAll(enAttente.map((e) => e.transactionId ?? e.eventId));
      aRelancer.addAll(
        aReprendre(
          enAttente,
          moi: moi,
          enCours: [...room.sendingQueueEventsByTxId, ..._enFileTxid],
        ),
      );
    }
    // ponytail: le ménage précède les relances ; un média posé à la même
    // milliseconde par l'utilisateur pourrait perdre son fichier, fenêtre
    // de l'ordre du démarrage.
    final base = client.database;
    if (base is BaseRempart) await base.garderSeulement(aGarder);
    aRelancer.forEach(_enFile);
    if (aRelancer.isNotEmpty) {
      debugPrint('MatrixService: ${aRelancer.length} envoi(s) repris');
    }
  }

  /// Comme le SDK : un refus du serveur (trop volumineux) arrête tout, une
  /// coupure se retente chaque seconde. Dix secondes seulement, et non le
  /// délai d'un message (`delaiEnvoi`, une semaine) : au-delà, la bulle se
  /// pose en attente et la file du salon prend le relais.
  Future<Uri> _televerserAvecReprise(Client client, MatrixFile f) async {
    final limite = DateTime.now().add(const Duration(seconds: 10));
    while (true) {
      try {
        return await client.uploadContent(
          f.bytes,
          filename: f.name,
          contentType: f.mimeType,
        );
      } on MatrixException {
        rethrow;
      } catch (_) {
        if (DateTime.now().isAfter(limite)) rethrow;
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  }

  /// Le média tel qu'il doit partir, et la vignette d'une vidéo.
  ///
  /// Une vidéo partait nue : ni vignette, ni durée, ni format. Le
  /// destinataire ne voyait qu'un fond sombre avec un bouton de lecture, sans
  /// savoir ce qu'elle montrait ni combien de temps elle durait. Le SDK
  /// chiffre et téléverse la vignette avec la vidéo (`thumbnail_file`).
  Future<(MatrixFile, MatrixImageFile?)> _preparerMedia(MatrixFile file) async {
    if (file is! MatrixVideoFile || file.duration != null) {
      return (await _avecDimensions(await _sansTraces(file)), null);
    }
    final analyse = await analyserVideo(file.bytes);
    if (analyse == null) return (file, null);
    final vignette = analyse.vignette;
    final dimensions =
        vignette == null ? null : await dimensionsImage(vignette);
    return (
      MatrixVideoFile(
        bytes: file.bytes,
        name: file.name,
        mimeType: file.mimeType,
        width: analyse.largeur,
        height: analyse.hauteur,
        duration: analyse.dureeMs,
      ),
      vignette == null
          ? null
          : MatrixImageFile(
              bytes: vignette,
              name: 'vignette.jpg',
              mimeType: 'image/jpeg',
              width: dimensions?.$1,
              height: dimensions?.$2,
            ),
    );
  }

  /// La photo sans sa position, son appareil ni son heure
  /// (`CompressionImage.sansTraces`), HD comprise : le contact n'a pas à
  /// savoir où elle a été prise. Le nom suit le type quand un HEIC devient
  /// JPEG.
  Future<MatrixFile> _sansTraces(MatrixFile file) async {
    if (!file.mimeType.startsWith('image/')) return file;
    final (octets, type) =
        await CompressionImage.sansTraces(file.bytes, file.mimeType);
    if (identical(octets, file.bytes)) return file;
    final point = file.name.lastIndexOf('.');
    final nom = type == file.mimeType
        ? file.name
        : '${point > 0 ? file.name.substring(0, point) : file.name}'
            '.${type == 'image/png' ? 'png' : 'jpg'}';
    return MatrixFile.fromMimeType(bytes: octets, name: nom, mimeType: type);
  }

  /// La photo, avec sa largeur et sa hauteur (`info.w`, `info.h`).
  ///
  /// Le SDK ne les calcule qu'avec des implémentations natives, que Rempart
  /// ne fournit pas : nos photos partaient sans, et chaque destinataire
  /// réservait une place au hasard, que l'arrivée de l'image redimensionnait
  /// sous ses yeux. L'en-tête suffit à les lire, sans décoder l'image.
  Future<MatrixFile> _avecDimensions(MatrixFile file) async {
    if (file is! MatrixImageFile || file.width != null) return file;
    final dimensions = await dimensionsImage(file.bytes);
    if (dimensions == null) return file;
    return MatrixImageFile(
      bytes: file.bytes,
      name: file.name,
      mimeType: file.mimeType,
      width: dimensions.$1,
      height: dimensions.$2,
    );
  }

  /// Retire un message, qu'il soit parti ou non.
  ///
  /// Deux gestes différents sous un même mot. Un message parvenu au serveur
  /// s'efface par une **rédaction**, qui demande au serveur d'en vider le
  /// contenu. Un message **jamais parti** n'y existe pas : il n'y a rien à y
  /// effacer, il faut le retirer de la file d'envoi locale.
  ///
  /// Les confondre ne rate pas à moitié, cela ne fait rien du tout : demander
  /// la rédaction d'un envoi en échec vise un identifiant que le serveur ne
  /// connaît pas (c'est celui de la transaction locale, pas un identifiant
  /// d'événement). Le bouton « Supprimer » restait donc sans effet, et c'est
  /// exactement sur les messages qu'on veut le plus effacer : ceux que le
  /// serveur a refusés, une vidéo trop lourde par exemple, qui restent en
  /// travers du fil avec leur pastille rouge.
  Future<void> supprimerMessage(Event message, {String? raison}) async {
    if (!message.status.isSent) {
      final txid = message.transactionId ?? message.eventId;
      // Le SDK retenterait sinon l'envoi au retour du réseau, même retiré
      // de la base (voir `ClientRempart.annules`).
      (message.room.client as ClientRempart).annules.add(txid);
      await message.cancelSend();
      await _effacerCacheEnvoi(message.room.client, txid);
      return;
    }
    await message.room.redactEvent(message.eventId, reason: raison);
  }

  /// Marque les messages comme lus
  Future<void> markAsRead(String roomId) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return;

    await room.setReadMarker(
      EventId(room.lastEvent?.eventId ?? ''),
      mRead: room.lastEvent?.eventId,
    );
  }

  // ============================================
  // Gestion des indicateurs de frappe
  // ============================================

  /// Envoie l'indicateur "en train d'écrire"
  Future<void> setTyping(String roomId, {required bool isTyping}) async {
    final room = _client!.getRoomById(RoomId(roomId));
    if (room == null) return;

    await room.setTyping(isTyping, timeout: isTyping ? 30000 : null);
  }

  /// Dit aux autres membres qu'on enregistre (ou plus) un vocal.
  ///
  /// Matrix n'a pas d'équivalent de `m.typing` pour cela : le signal part
  /// directement aux appareils des membres (`typeSignalEnregistrement`).
  Future<void> signalerEnregistrement(
    String roomId, {
    required bool actif,
  }) async {
    final client = _client!;
    final room = client.getRoomById(RoomId(roomId));
    if (room == null) return;

    final destinataires = {
      for (final membre in room.getParticipants()) membre.id,
      // L'état des membres peut manquer : en tête-à-tête, le contact est
      // connu autrement.
      if (room.directChatMatrixID != null) room.directChatMatrixID!,
    }..remove(client.userID);
    if (destinataires.isEmpty) return;

    await client.sendToDevicesOfUserIds(
      destinataires,
      typeSignalEnregistrement,
      contenuSignalEnregistrement(
        roomId,
        actif: actif,
        maintenant: DateTime.now(),
      ),
    );
  }

  // ============================================
  // Gestion de la présence
  // ============================================

  /// Met à jour le statut de présence
  Future<void> setPresence(PresenceType presence,
      {String? statusMessage}) async {
    await _client!.setPresence(
      _client!.userID!,
      presence,
      statusMsg: statusMessage,
    );
  }

  // ============================================
  // Utilitaires
  // ============================================

  /// Génère l'ID Matrix complet à partir d'un nom d'utilisateur
  String getFullUserId(String username) {
    if (username.startsWith('@') && username.contains(':')) {
      return username;
    }
    return '@$username:${MatrixConstants.domain}';
  }

  /// Construit le mxid unifié d'un utilisateur à partir de son id Supabase.
  ///
  /// DOIT rester cohérent avec la création de compte (`auth_service`) :
  /// localpart = `u_<uuid sans tirets>`. Ne pas dériver du `username` du profil :
  /// c'est un schéma incompatible, le compte n'existe pas sous `@username` et
  /// l'invitation partirait vers un utilisateur fantôme.
  String matrixUserIdForSupabaseId(String supabaseId) {
    return getFullUserId('u_${supabaseId.replaceAll('-', '')}');
  }

  /// Inverse de [matrixUserIdForSupabaseId] : retrouve l'id Supabase (UUID) à
  /// partir d'un mxid unifié `@u_<uuid sans tirets>:domain`.
  ///
  /// Renvoie null si le mxid ne suit pas ce schéma (bot `@rempart_*`/`@ubot_*`,
  /// ou autre compte) : dans ce cas il n'y a pas de profil Supabase associé.
  String? supabaseIdFromMatrixUserId(String mxid) {
    final localpart = getLocalpart(mxid);
    if (!localpart.startsWith('u_')) return null;
    final hex = localpart.substring(2);
    if (hex.length != 32 || !RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(hex)) {
      return null;
    }
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  /// Les identifiants Supabase des personnes dont le nom correspond à
  /// [terme], parmi celles avec qui l'on partage une conversation.
  ///
  /// L'annuaire de Synapse ne rend que celles-là (`search_all_users` à faux,
  /// le défaut, que rien ne change dans `homeserver.yaml`) : c'est lui qui
  /// borne la recherche par nom affiché, sans liste de contacts à tenir, et
  /// sans membres manquants (il ne dépend pas de l'état chargé des salons).
  /// Les bots en sont écartés, comme soi-même.
  Future<List<String>> contactsCorrespondants(String terme) async {
    final client = _client;
    if (client == null || !client.isLogged()) return const [];
    final reponse = await client.searchUserDirectory(terme, limit: 20);
    final ids = <String>[];
    for (final utilisateur in reponse.results) {
      if (utilisateur.userId == client.userID) continue;
      final id = supabaseIdFromMatrixUserId(utilisateur.userId);
      if (id != null) ids.add(id);
    }
    return ids;
  }

  /// Extrait le nom local d'un ID Matrix
  String getLocalpart(String userId) {
    if (userId.startsWith('@')) {
      final colonIndex = userId.indexOf(':');
      if (colonIndex > 0) {
        return userId.substring(1, colonIndex);
      }
      return userId.substring(1);
    }
    return userId;
  }

}

/// Un envoi groupé qui n'est pas allé au bout : [envoyes] médias sont partis,
/// [cause] dit pourquoi les autres non (null si le serveur a seulement refusé
/// des messages, restés dans la conversation, marqués en échec).
class EnvoiInterrompu implements Exception {
  const EnvoiInterrompu(this.envoyes, this.cause);

  final int envoyes;
  final Object? cause;

  @override
  String toString() => '$envoyes envoyé(s), puis : ${cause ?? 'échec'}';
}
