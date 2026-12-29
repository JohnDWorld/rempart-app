import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as flutter_vod;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import '../core/plateforme.dart';
import '../core/utils/derivation_mot_de_passe.dart';
import '../data/services/bot_gateway_service.dart';
import '../data/services/brouillons.dart';
import '../data/services/fichiers_dechiffres.dart';
import '../data/services/matrix_service.dart';
import '../data/services/notification_service.dart';
import '../data/services/push_service.dart';
import '../data/services/sync_arriere_plan_service.dart';
import 'connexion_derivee.dart';

/// Provider pour le service d'authentification
final authServiceProvider = Provider<AuthService>((ref) {
  return AuthService(Supabase.instance.client);
});

/// Provider pour l'état de l'utilisateur courant
final currentUserProvider = StreamProvider<User?>((ref) {
  return Supabase.instance.client.auth.onAuthStateChange.map(
    (event) => event.session?.user,
  );
});

/// Service d'authentification via Supabase + Matrix
class AuthService {
  AuthService(this._client);

  final SupabaseClient _client;

  /// Recovery key E2E générée au dernier setup (à afficher une seule fois).
  String? _pendingRecoveryKey;

  /// Future du durcissement E2E lancé en tâche de fond (voir
  /// [_startEncryptionSetup]). Permet à l'UI d'attendre la clé de récupération
  /// sans bloquer la navigation post-inscription.
  Future<String?>? _e2eSetupFuture;

  /// Coffre à monter dès qu'une session Matrix s'ouvrira : à la connexion ou à
  /// l'inscription la messagerie peut être injoignable, et la phrase dérivée ne
  /// se retrouve ensuite qu'avec le mot de passe. En mémoire seulement.
  ({String userId, String phrase, _Migration? migration})? _coffreEnAttente;

  int _misesEnPlace = 0;

  /// Vrai tant qu'une mise en place du coffre tourne en tâche de fond.
  bool get miseEnPlaceDuCoffreEnCours => _misesEnPlace > 0;

  /// Client Supabase
  SupabaseClient get client => _client;

  /// Récupère puis efface la recovery key E2E en attente d'affichage.
  String? consumePendingRecoveryKey() {
    final key = _pendingRecoveryKey;
    _pendingRecoveryKey = null;
    return key;
  }

  /// Attend la fin du durcissement E2E lancé en tâche de fond (no-op s'il n'y en
  /// a pas). Ne consomme pas la clé : l'appelant lit [consumePendingRecoveryKey]
  /// seulement s'il est encore monté et prêt à l'afficher (sinon la clé reste
  /// disponible pour le prochain affichage de l'écran, jamais perdue).
  Future<void> awaitE2eSetup() async {
    final future = _e2eSetupFuture;
    if (future == null) return;
    try {
      await future;
    } catch (_) {
      // Erreurs déjà loguées dans _startEncryptionSetup.
    }
  }

  /// Lance le durcissement E2E (SSSS + cross-signing + key backup) en tâche de
  /// fond, hors du chemin critique de l'inscription/connexion (évite le gel de
  /// l'UI). La clé de récupération éventuelle est stockée dans
  /// [_pendingRecoveryKey] et exposée via [awaitPendingRecoveryKey].
  ///
  /// [phraseDuCoffre] ouvre le coffre. Avec [migration], le compte date d'avant
  /// la dérivation : son coffre est d'abord refermé sur la phrase dérivée.
  void _startEncryptionSetup(
    String userId, {
    required String phraseDuCoffre,
    _Migration? migration,
  }) {
    _misesEnPlace++;
    _e2eSetupFuture = () async {
      try {
        final matrixPassword = await _getOrCreateMatrixPassword(userId);
        // Posée ici, avec le reste de ce qui se règle une fois connecté : la
        // règle vit côté compte, il faut donc la reposer sur chaque serveur où
        // l'on ouvre une session, pas seulement à la première.
        await MatrixService.instance.activerNotificationsDeReaction();
        // Sans chiffrement sur l'appareil, le coffre ne peut pas être
        // re-chiffré : migrer le seul compte le laisserait fermé par une
        // phrase que plus rien ne produit. On attend une prochaine connexion.
        final chiffrementActif =
            MatrixService.instance.client?.encryptionEnabled ?? false;
        final key = migration != null && chiffrementActif
            ? await _migrer(migration, matrixPassword)
            : await MatrixService.instance
                .setupOrUnlockEncryption(phraseDuCoffre, matrixPassword);
        _garderLaCle(userId, key);
        return key;
      } catch (e) {
        debugPrint('Matrix: durcissement E2E (tâche de fond) échoué: $e');
        return null;
      } finally {
        _misesEnPlace--;
      }
    }();
  }

  /// La mise en place peut aboutir après une déconnexion : la clé d'un compte
  /// ne se montre jamais au suivant.
  void _garderLaCle(String userId, String? cle) {
    // Sans clé neuve, celle qui attend d'être montrée reste.
    if (cle != null && currentUser?.id == userId) _pendingRecoveryKey = cle;
  }

  /// Monte le coffre de clés qui ne l'est pas. Rien n'est jamais effacé : un
  /// coffre déjà là s'ouvre et se complète. Faux si le mot de passe est faux.
  Future<bool> mettreEnPlaceLeCoffre(String motDePasse) => _surLeCoffre(
        motDePasse,
        MatrixService.instance.setupOrUnlockEncryption,
      );

  /// Nouvelle clé de récupération pour le même coffre, quand l'ancienne est
  /// perdue ou n'a jamais été montrée. Les secrets migrent, rien n'est perdu.
  Future<bool> nouvelleCleDeRecuperation(String motDePasse) => _surLeCoffre(
        motDePasse,
        (phrase, motDePasseMatrix) => MatrixService.instance
            .rechiffrerSsss(phrase, phrase, motDePasseMatrix),
      );

  Future<bool> _surLeCoffre(
    String motDePasse,
    Future<String?> Function(String phrase, String motDePasseMatrix) faire,
  ) async {
    // Le mot de passe d'abord : un coffre créé sur une faute de frappe ne
    // s'ouvrirait plus jamais.
    final phrase = await verifierMotDePasse(motDePasse);
    if (phrase == null) return false;
    _coffreEnAttente = null;
    await awaitE2eSetup();
    // Après la vérification, qui ouvre une session Supabase neuve : celle-ci
    // est ainsi rattachée à cet appareil.
    final user = currentUser!;
    await ensureMatrixSession(user);
    _garderLaCle(
      user.id,
      await faire(phrase, await _getOrCreateMatrixPassword(user.id)),
    );
    return true;
  }

  /// Fait passer un compte d'avant la dérivation au nouveau schéma.
  ///
  /// Même ordre que le changement de mot de passe : le coffre d'abord, le
  /// compte ensuite. Tant que le compte n'a pas bougé, un échec se rattrape à
  /// la connexion suivante, qui refera la même migration. Rend la nouvelle clé
  /// de récupération : re-chiffrer le coffre en crée une, et l'ancienne ne
  /// vaut plus rien.
  Future<String?> _migrer(_Migration m, String matrixPassword) async {
    final matrix = MatrixService.instance;
    String? cle;

    // 1. Le coffre. Il peut déjà être sur la phrase dérivée, si une tentative
    // précédente s'est arrêtée entre les deux étapes : on le reconnaît sans y
    // toucher, puis on se contente de l'ouvrir.
    if (await matrix.coffreSOuvreAvec(m.secrets.coffre)) {
      cle = await matrix.setupOrUnlockEncryption(
        m.secrets.coffre,
        matrixPassword,
      );
    } else {
      try {
        cle = await matrix.rechiffrerSsss(
          m.ancienne,
          m.secrets.coffre,
          matrixPassword,
        );
      } catch (e) {
        debugPrint('Mot de passe: coffre non migré, compte laissé tel quel '
            '($e)');
        return matrix.setupOrUnlockEncryption(m.ancienne, matrixPassword);
      }
    }

    // 2. Le compte.
    try {
      await _client.auth.updateUser(
        UserAttributes(
          password: m.secrets.connexion,
          data: {cleVersionMotDePasse: 2},
        ),
      );
    } catch (e) {
      debugPrint('Mot de passe: compte non migré, retour du coffre ($e)');
      try {
        // Le compte connaît toujours l'ancien mot de passe : le coffre y
        // retourne, et tout est comme avant.
        return await matrix.rechiffrerSsss(
          m.secrets.coffre,
          m.ancienne,
          matrixPassword,
        );
      } catch (e2) {
        // Le coffre reste sur la phrase dérivée. Elle se retrouve à partir du
        // même mot de passe, et la prochaine connexion reprendra à l'étape 2.
        debugPrint('Mot de passe: retour du coffre impossible ($e2)');
        return cle;
      }
    }
    await _memoriserMigre(m.email);
    return cle;
  }

  /// Dérive les secrets de [motDePasse] pour [email], par défaut l'adresse du
  /// compte connecté.
  ///
  /// PBKDF2 passe par vodozemac, natif : le même calcul en Dart pur prendrait
  /// plusieurs secondes sur un téléphone, et bien plus dans un navigateur.
  Future<SecretsDuMotDePasse> deriver(
    String motDePasse, {
    String? email,
  }) async {
    final adresse = email ?? currentUser?.email;
    if (adresse == null) {
      throw StateError('Aucune adresse pour dériver le mot de passe');
    }
    if (!vod.isInitialized()) await flutter_vod.init();
    return deriverSecrets(
      email: adresse,
      motDePasse: motDePasse,
      pbkdf2: (m, s, n) =>
          vod.CryptoUtils.pbkdf2(passphrase: m, salt: s, iterations: n),
    );
  }

  ConnexionDerivee<AuthResponse> _connexion(String email) => ConnexionDerivee(
        seConnecter: (secret) =>
            _client.auth.signInWithPassword(email: email, password: secret),
        dejaMigre: () => _dejaMigre(email),
        memoriserMigre: () => _memoriserMigre(email),
      );

  static String _cleMigre(String email) =>
      'mot_de_passe_derive:${normaliserEmail(email)}';

  Future<bool> _dejaMigre(String email) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_cleMigre(email)) ?? false;
  }

  Future<void> _memoriserMigre(String email) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_cleMigre(email), true);
  }

  /// Utilisateur courant
  User? get currentUser => _client.auth.currentUser;

  /// Session courante
  Session? get currentSession => _client.auth.currentSession;

  /// L'utilisateur est-il connecté ?
  bool get isLoggedIn => currentSession != null;

  /// Stream des changements d'état d'auth
  Stream<AuthState> get onAuthStateChange => _client.auth.onAuthStateChange;

  /// Annonce le durcissement E2E dès le début d'une connexion, avant même que
  /// Supabase réponde, et le tient jusqu'à ce qu'il soit lancé (ou qu'il n'y
  /// en ait pas, connexion ratée comprise).
  ///
  /// L'accueil s'affiche dès que Supabase rend une session, avant que la
  /// session Matrix soit ouverte, et donc avant que [_startEncryptionSetup]
  /// existe. [awaitE2eSetup] ne trouvait alors rien à attendre : l'accueil
  /// demandait à un autre appareil de confirmer une session que le coffre
  /// allait signer quelques secondes plus tard (relevé le 2026-10-23 sur la
  /// version web, où la session Matrix met plusieurs secondes à s'ouvrir), et
  /// la clé de récupération d'un premier coffre pouvait ne jamais s'afficher.
  Future<T> _annoncerDurcissement<T>(Future<T> Function() connexion) async {
    final attente = Completer<String?>();
    _e2eSetupFuture = attente.future;
    try {
      return await connexion();
    } finally {
      final lance = _e2eSetupFuture;
      attente.complete(identical(lance, attente.future) ? null : lance);
    }
  }

  /// Inscription avec email et mot de passe (Supabase + Matrix)
  Future<AuthResponse> signUp({
    required String email,
    required String password,
    String? displayName,
    String? username,
  }) =>
      _annoncerDurcissement(
        () => _inscrire(
          email: email,
          password: password,
          displayName: displayName,
          username: username,
        ),
      );

  Future<AuthResponse> _inscrire({
    required String email,
    required String password,
    String? displayName,
    String? username,
  }) async {
    // 1. Inscription Supabase, avec la valeur dérivée : le mot de passe ne
    // quitte pas l'appareil (voir `derivation_mot_de_passe.dart`).
    final secrets = await deriver(password, email: email);
    final response = await _client.auth.signUp(
      email: email,
      password: secrets.connexion,
      // Le lien du courriel mène à une page « Adresse confirmée » du site, qui
      // renvoie dans l'application. Sans lui, Supabase retombait sur son
      // `SITE_URL`, la version navigateur, qui ouvrait une session web : on
      // s'était inscrit sur son téléphone et on se retrouvait dans un
      // navigateur. Pas l'application directement : elle recevrait une session
      // sans le mot de passe, qui est ce qui ouvre le coffre de chiffrement
      // (voir la page, `rempart-backend/web/adresse-confirmee.html`).
      emailRedirectTo: 'https://rempart-messenger.fr/adresse-confirmee.html',
      data: {
        'display_name': ?displayName,
        // Le déclencheur `handle_new_user` le reprend s'il est permis et
        // libre, et en tire un au hasard sinon : jamais l'adresse e-mail.
        'username': ?username,
        cleVersionMotDePasse: 2,
      },
    );

    if (response.user != null) {
      await _memoriserMigre(email);

      // 2. Le profil Supabase, l'application ne l'écrit pas : le déclencheur
      // `handle_new_user` le crée avec le compte, nom d'affichage compris
      // (passé dans `data`). Elle l'écrivait en double, et quand la
      // confirmation par e-mail est exigée (la production), `signUp` ne rend
      // pas de session : l'écriture partait sans compte, la base la refusait,
      // et l'inscription affichait une erreur alors que le compte existait
      // (vécu le 2026-09-28, à la première inscription en production).
      //
      // Sans session, Matrix et le coffre attendent la première connexion,
      // qui les monte (`signIn`).
      if (response.session == null) return response;

      // 3. Session Matrix (awaitée, rapide) puis durcissement E2E en tâche de
      // fond : le bootstrap E2E gèle l'UI ~21s s'il est awaité ici. On laisse
      // l'app naviguer vers l'accueil tout de suite ; la clé de récupération
      // est présentée quand le setup est prêt (awaitPendingRecoveryKey).
      _coffreEnAttente = (
        userId: response.user!.id,
        phrase: secrets.coffre,
        migration: null,
      );
      try {
        await ensureMatrixSession(response.user!);
      } catch (e) {
        debugPrint(
            "Matrix: session non établie à l'inscription (on continue): $e");
      }
    }

    return response;
  }

  /// Connexion avec email et mot de passe (Supabase + Matrix)
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) =>
      _annoncerDurcissement(
        () => _connecter(email: email, password: password),
      );

  Future<AuthResponse> _connecter({
    required String email,
    required String password,
  }) async {
    // 1. Connexion Supabase, avec la valeur dérivée, et le mot de passe tel
    // quel en repli pour un compte d'avant la dérivation.
    final secrets = await deriver(password, email: email);
    final issue = await _connexion(email).connecter(secrets, password);
    final response = issue.reponse;

    // 2. Session Matrix (awaitée) puis durcissement/déverrouillage E2E en tâche
    // de fond (idem inscription : ne doit pas bloquer l'arrivée sur l'accueil).
    // Un compte ancien est migré au passage : son coffre s'ouvre encore avec
    // le mot de passe tel quel, qui sert une dernière fois.
    if (response.user != null) {
      _coffreEnAttente = (
        userId: response.user!.id,
        phrase: issue.ancienMotDePasse ? password : secrets.coffre,
        migration: issue.ancienMotDePasse
            ? _Migration(email: email, ancienne: password, secrets: secrets)
            : null,
      );
      try {
        await ensureMatrixSession(response.user!);
      } catch (e) {
        debugPrint(
            'Matrix: session non établie à la connexion (on continue): $e');
      }
    }

    return response;
  }

  /// Assure une session Matrix pour l'utilisateur Supabase (chemin unifié).
  ///
  /// Username = `u_<uuid sans tirets>`. Mot de passe aléatoire (jamais dérivé
  /// de l'UUID), stocké dans le secure storage et dans Supabase
  /// (`matrix_credentials`, RLS propriétaire). Tente la connexion, puis
  /// l'inscription si le compte n'existe pas encore.
  Future<void> ensureMatrixSession(User user) async {
    await MatrixService.instance.init();

    // Appareil retiré, déconnexion en cours : surtout ne pas le recréer.
    if (MatrixService.instance.sessionRetiree) return;

    final username = _matrixUsername(user.id);
    final expectedMxid = MatrixService.instance.getFullUserId(username);

    // `init()` restaure la session Matrix depuis la base locale : elle peut
    // appartenir à un AUTRE utilisateur (logout Matrix échoué, app non
    // redémarrée entre deux comptes...). Ne jamais la réutiliser sans vérifier
    // son propriétaire, sinon le nouvel utilisateur voit les conversations du
    // précédent et peut écrire en son nom.
    if (MatrixService.instance.isLoggedIn) {
      final currentMxid = MatrixService.instance.currentUserId;
      if (currentMxid == expectedMxid) {
        // Bonne session, rien à rétablir. Les raccrochages (BotFather, push)
        // restent nécessaires : ils valent pour chaque démarrage, pas
        // seulement pour une connexion fraîche.
        _apresSessionMatrix(user.id);
        return;
      }

      debugPrint(
        'Matrix: session étrangère détectée ($currentMxid != $expectedMxid), '
        'fermeture avant reconnexion',
      );
      try {
        await MatrixService.instance.logout();
      } catch (e) {
        // Le SDK vide la session locale dans un `finally`, même si la requête
        // de logout échoue côté serveur : on peut poursuivre sans risque de
        // conserver la session de l'autre compte.
        debugPrint(
            'Matrix: logout serveur incomplet (session locale vidée): $e');
      }
    }

    final password = await _getOrCreateMatrixPassword(user.id);
    final displayName = user.userMetadata?['display_name'] as String?;

    try {
      await MatrixService.instance.login(
        username: username,
        password: password,
      );
      debugPrint('Matrix: connecté en tant que $username');
    } catch (loginError) {
      debugPrint('Matrix: login échoué ($loginError), tentative inscription');
      await _creerCompteMatrix(username, password, displayName);
      debugPrint('Matrix: compte créé pour $username');
    }

    _apresSessionMatrix(user.id);
  }

  /// Crée le compte Matrix, par la passerelle d'abord.
  ///
  /// La passerelle détient le secret partagé de Synapse : elle sait donc créer
  /// un compte alors que l'inscription publique est FERMÉE, et ne le fait
  /// qu'après avoir vérifié auprès de Supabase que l'adresse est confirmée.
  /// C'est ce qui permet de fermer `enable_registration` sur le serveur, une
  /// API que tout l'internet peut sinon appeler pour créer des comptes en
  /// masse, sans passer par Rempart.
  ///
  /// Le repli sur l'inscription directe reste là **pour le développement** :
  /// une instance locale n'a pas forcément de passerelle, et un serveur dont
  /// l'inscription est ouverte l'acceptera. En production il ne sert pas, la
  /// passerelle répondant la première ; s'il servait, Synapse refuserait de
  /// toute façon.
  Future<void> _creerCompteMatrix(
    String username,
    String password,
    String? displayName,
  ) async {
    try {
      await BotGatewayService().provisionMatrixAccount(password);
      await MatrixService.instance.login(
        username: username,
        password: password,
      );
      if (displayName != null && displayName.isNotEmpty) {
        await MatrixService.instance.definirNomAffiche(displayName);
      }
      return;
    } catch (e) {
      debugPrint('Matrix: provisioning par la passerelle indisponible ($e), '
          'repli sur inscription directe');
    }
    await MatrixService.instance.register(
      username: username,
      password: password,
      displayName: displayName,
    );
  }

  /// Nom affiché de l'utilisateur courant, lu dans son profil Supabase.
  ///
  /// Source de vérité des noms dans Rempart : Matrix ne fait que la recopier.
  Future<String?> _nomDuProfil() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return null;
    final row = await _client
        .from('profiles')
        .select('display_name')
        .eq('id', userId)
        .maybeSingle();
    return row?['display_name'] as String?;
  }

  /// Raccrochages effectués une fois la session Matrix disponible.
  ///
  /// Tous hors chemin critique (fire-and-forget) : ces appels réseau ne doivent
  /// jamais retarder l'arrivée sur l'accueil, ni faire échouer la connexion si
  /// un service est lent ou injoignable.
  void _apresSessionMatrix(String userId) {
    final attente = _coffreEnAttente;
    if (attente != null && attente.userId == userId) {
      _coffreEnAttente = null;
      _startEncryptionSetup(
        userId,
        phraseDuCoffre: attente.phrase,
        migration: attente.migration,
      );
    }

    // Lue tant qu'on est en ligne : le SDK l'exige avant tout envoi de
    // fichier, et sans l'avoir jamais lue, une photo envoyée hors ligne passait
    // « Non envoyé » aussitôt, sans jamais repartir.
    unawaited(MatrixService.instance.limiteEnvoi());

    // Aligne le nom affiché côté Matrix sur le profil Supabase. Sans lui, le
    // serveur ne connaît que `u_<uuid>`, et tout ce qui lit un nom hors de
    // l'application (notification composée dans l'isolate, bots dans un
    // groupe) n'a qu'un identifiant à montrer.
    unawaited(
      _nomDuProfil().then(MatrixService.instance.harmoniserNomAffiche).catchError(
        (Object e) {
          debugPrint('Matrix: nom affiché non harmonisé (on continue): $e');
        },
      ),
    );

    // Les bots de l'utilisateur sont connus d'office : leurs invitations
    // s'acceptent seules (voir `MatrixService.definirMesBots`). En cas
    // d'échec, elles arrivent en demande, ce qui reste acceptable.
    unawaited(
      BotGatewayService().myBots().then(
            (liste) => MatrixService.instance
                .definirMesBots(liste.bots.map((b) => b.mxid)),
            onError: (Object e) =>
                debugPrint('Mes bots indisponibles pour les invitations : $e'),
          ),
    );

    // Lie le mxid Matrix au compte Supabase, pour que BotFather sache à qui
    // appartiennent les bots.
    final mxid = MatrixService.instance.currentUserId;
    if (mxid != null) {
      unawaited(
        BotGatewayService().linkMatrix(mxid).catchError((Object e) {
          debugPrint('BotFather: link mxid non effectué (on continue): $e');
        }),
      );
    }

    // Notifications : UnifiedPush si un distributeur est installé (couvre
    // l'app fermée), sinon repli sur un service de premier plan qui garde la
    // connexion de l'app vivante en arrière-plan. Les deux sont exclusifs :
    // inutile d'imposer une notification permanente quand le push suffit.
    unawaited(
      PushService.instance.demarrer().then((transport) async {
        if (transport == TransportPush.aucun) {
          await SyncArrierePlanService.instance.demarrer();
        } else {
          await SyncArrierePlanService.instance.arreter();
        }
      }).catchError((Object e) {
        debugPrint('Push: démarrage impossible (on continue): $e');
      }),
    );

    // Dit au serveur à quel appareil appartient cette session Supabase : sans
    // cela, elle serait fermée avec celle d'un appareil retiré.
    final appareil = MatrixService.instance.appareilCourant;
    if (appareil != null) {
      unawaited(
        _client.rpc<dynamic>(
          'inscrire_appareil',
          params: {'appareil': appareil},
        ).then(
          (_) {},
          onError: (Object e) => debugPrint('Appareil non inscrit : $e'),
        ),
      );
    }
  }

  /// Username Matrix unique et valide dérivé de l'ID Supabase.
  String _matrixUsername(String userId) => 'u_${userId.replaceAll('-', '')}';

  /// Vérifie [motDePasse] et rend la phrase qui ouvre AUJOURD'HUI le coffre de
  /// clés, ou null si le mot de passe est faux.
  ///
  /// La phrase et non un booléen : pour un compte d'avant la dérivation, c'est
  /// encore le mot de passe tel quel, et l'appelant qui re-chiffre le coffre
  /// doit l'ouvrir avec ce qui l'ouvre vraiment.
  ///
  /// Supabase n'offre pas de « vérifier sans changer » : on re-signe donc avec
  /// l'adresse du compte, ce qui échoue si le mot de passe est faux et se
  /// contente de rafraîchir la session sinon. Volontairement `_client.auth`
  /// plutôt que [signIn], pour ne pas relancer toute la mise en place Matrix.
  Future<String?> verifierMotDePasse(String motDePasse) async {
    final email = currentUser?.email;
    if (email == null) return null;
    final secrets = await deriver(motDePasse, email: email);
    try {
      final issue = await _connexion(email).connecter(secrets, motDePasse);
      return issue.ancienMotDePasse ? motDePasse : secrets.coffre;
    } on AuthException catch (e) {
      // Injoignable ou trop d'essais : le mot de passe n'est pas en cause.
      if (!identifiantsRefuses(e)) rethrow;
      return null;
    }
  }

  /// Le compte connaît-il déjà [secrets] ? Après un enregistrement en erreur, la
  /// réponse a pu se perdre alors que le serveur l'avait pris. Null quand le
  /// serveur ne répond pas : on ne sait pas.
  Future<bool?> motDePasseApplique(SecretsDuMotDePasse secrets) async {
    final email = currentUser?.email;
    if (email == null) return null;
    try {
      await _client.auth
          .signInWithPassword(email: email, password: secrets.connexion);
      await _memoriserMigre(email);
      return true;
    } on AuthException catch (e) {
      // Seul un refus des identifiants le dit : une limite de débit, non.
      return identifiantsRefuses(e) ? false : null;
    } catch (_) {
      return null;
    }
  }

  /// Enregistre un nouveau mot de passe, sous sa forme dérivée.
  ///
  /// Le compte est marqué migré au passage : un compte ancien qui change de
  /// mot de passe, ou le réinitialise, passe ainsi au nouveau schéma.
  Future<UserResponse> enregistrerMotDePasse(
    SecretsDuMotDePasse secrets,
  ) async {
    // La phrase gardée de côté n'est plus la bonne.
    _coffreEnAttente = null;
    final reponse = await _client.auth.updateUser(
      UserAttributes(
        password: secrets.connexion,
        data: {cleVersionMotDePasse: 2},
      ),
    );
    final email = reponse.user?.email ?? currentUser?.email;
    if (email != null) await _memoriserMigre(email);
    return reponse;
  }

  /// Mot de passe Matrix de l'utilisateur connecté, ou null hors session.
  ///
  /// Aléatoire et jamais montré : il sert aux opérations que le serveur
  /// protège par une ré-authentification, comme fermer une session à distance.
  /// À ne pas confondre avec le mot de passe du compte, que l'utilisateur
  /// choisit et dont l'appareil dérive la phrase secrète du coffre SSSS.
  Future<String?> motDePasseMatrix() async {
    final userId = currentUser?.id;
    if (userId == null) return null;
    return _getOrCreateMatrixPassword(userId);
  }

  /// Après le retrait d'un appareil : ferme les sessions Supabase qui ne sont à
  /// aucun des [appareilsGardes], puis change le mot de passe Matrix, dont
  /// l'appareil retiré garde une copie (REMPART-96).
  Future<void> couperLesAutresAcces(List<String> appareilsGardes) async {
    final userId = currentUser!.id;
    await _client.rpc<dynamic>(
      'couper_autres_sessions',
      params: {'appareils_gardes': appareilsGardes},
    );
    final ancien = await _getOrCreateMatrixPassword(userId);
    final nouveau = _generateSecurePassword();
    await MatrixService.instance.changerMotDePasse(ancien, nouveau);
    try {
      await _client.from('matrix_credentials').upsert({
        'user_id': userId,
        'matrix_password': nouveau,
      });
    } catch (_) {
      // Sinon le compte aurait un mot de passe que plus personne ne connaît.
      await MatrixService.instance.changerMotDePasse(nouveau, ancien);
      rethrow;
    }
    if (!estWeb) {
      await const FlutterSecureStorage()
          .write(key: 'matrix_password_$userId', value: nouveau);
    }
  }

  /// Récupère, ou génère puis persiste, le mot de passe Matrix de l'utilisateur.
  ///
  /// Le cache local est sauté dans un navigateur, et c'est délibéré :
  /// `flutter_secure_storage` y refuse de fonctionner hors contexte sécurisé
  /// (« only works in secure contexts »), ce qui faisait échouer toute la
  /// session Matrix sur une page servie en HTTP. Même en HTTPS on s'en
  /// passerait : sur le web il ne fait que chiffrer avec une clé rangée dans
  /// le `localStorage` d'à côté, ce qui protège peu. Supabase reste la source
  /// de vérité, sous RLS, et une relecture par session ne coûte rien.
  Future<String> _getOrCreateMatrixPassword(String userId) async {
    const storage = FlutterSecureStorage();
    final storageKey = 'matrix_password_$userId';

    // La base d'abord : le mot de passe change quand un appareil est retiré,
    // et une copie périmée ne passerait plus. La copie sert hors ligne.
    final cached = estWeb ? null : await storage.read(key: storageKey);
    final String? existing;
    try {
      final row = await _client
          .from('matrix_credentials')
          .select('matrix_password')
          .eq('user_id', userId)
          .maybeSingle()
          .timeout(const Duration(seconds: 10));
      existing = row?['matrix_password'] as String?;
    } catch (_) {
      if (cached != null) return cached;
      rethrow;
    }
    if (existing != null) {
      if (!estWeb && existing != cached) {
        await storage.write(key: storageKey, value: existing);
      }
      return existing;
    }
    if (cached != null) return cached;

    // 3. Première fois : mot de passe aléatoire, persisté secure storage + Supabase
    final password = _generateSecurePassword();
    await _client.from('matrix_credentials').upsert({
      'user_id': userId,
      'matrix_password': password,
    });
    if (!estWeb) await storage.write(key: storageKey, value: password);
    return password;
  }

  /// Génère un mot de passe aléatoire cryptographiquement sûr.
  String _generateSecurePassword() {
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    return base64Url.encode(bytes);
  }

  /// Connexion avec OAuth (Google, Apple, etc.)
  Future<bool> signInWithOAuth(OAuthProvider provider) {
    return _client.auth.signInWithOAuth(
      provider,
      redirectTo: 'fr.rempart-messenger.app://login-callback',
    );
  }

  /// Déconnexion (Supabase + Matrix)
  Future<void> signOut() async {
    // Les messages commencés et non envoyés appartiennent au compte qui part :
    // du texte en clair, qui n'a rien à faire sur l'appareil après lui.
    await _oublierLesBrouillons();

    // Ni le mot de passe gardé de côté ni la clé ne passent au compte suivant.
    _coffreEnAttente = null;
    _pendingRecoveryKey = null;

    // Déconnexion Matrix
    try {
      await MatrixService.instance.logout();
      debugPrint('Matrix: Déconnecté');
    } catch (e) {
      debugPrint('Matrix logout error: $e');
    }

    await _effacerLesTraces();

    // Déconnexion Supabase
    await _client.auth.signOut();
  }

  /// Rend la session d'avant un lien « mot de passe oublié » abandonné.
  Future<void> reprendreSession(Session session) => _client.auth.setSession(
        session.refreshToken!,
        accessToken: session.accessToken,
      );

  /// Réinitialisation du mot de passe
  Future<void> resetPassword({required String email}) async {
    await _client.auth.resetPasswordForEmail(
      email,
      // Un navigateur ne sait pas ouvrir le schéma de l'application : la
      // version web se fait renvoyer chez elle (REMPART-124).
      redirectTo: estWeb
          ? Uri.base.origin
          : 'fr.rempart-messenger.app://reset-callback',
    );
  }

  /// Mise à jour du profil
  Future<UserResponse> updateProfile({
    String? email,
    String? displayName,
    String? avatarUrl,
  }) {
    final data = <String, dynamic>{};
    if (displayName != null) data['display_name'] = displayName;
    if (avatarUrl != null) data['avatar_url'] = avatarUrl;

    return _client.auth.updateUser(
      UserAttributes(
        email: email,
        data: data.isNotEmpty ? data : null,
      ),
    );
  }

  /// Récupérer le profil utilisateur
  Future<Map<String, dynamic>?> getProfile(String userId) async {
    final response =
        await _client.from('profiles').select().eq('id', userId).maybeSingle();
    return response;
  }

  /// Supprimer le compte
  /// Efface définitivement le compte et tout ce qui s'y rattache.
  ///
  /// Le travail se fait côté serveur, dans la gateway : effacer un compte
  /// Supabase demande la clé de service, qui ne doit jamais se trouver dans
  /// une application distribuée. L'app présente son JWT, la gateway fait le
  /// reste (bots, compte Matrix, compte Supabase, avatars).
  ///
  /// La déconnexion locale suit, quoi qu'il arrive ensuite : le compte n'existe
  /// plus, rester connecté dessus n'aurait aucun sens.
  Future<void> deleteAccount() async {
    await BotGatewayService().deleteAccount();
    await _oublierLesBrouillons();
    try {
      await MatrixService.instance.logout();
    } catch (e) {
      debugPrint('Suppression: déconnexion Matrix ignorée ($e)');
    }
    await _effacerLesTraces();
    await _client.auth.signOut();
  }

  /// Ce qu'un compte laisse hors de la base Matrix, que le SDK vide lui-même :
  /// ses notifications avec leur texte, les fichiers en attente d'envoi (en
  /// clair) et son mot de passe Matrix. Best-effort, comme les brouillons.
  Future<void> _effacerLesTraces() async {
    for (final effacer in <Future<void> Function()>[
      NotificationService.instance.effacerTout,
      MatrixService.instance.effacerEnvois,
      effacerFichiersDechiffres,
      if (!estWeb)
        () => effacerMotsDePasseMatrix(const FlutterSecureStorage()),
    ]) {
      try {
        await effacer();
      } catch (e) {
        debugPrint('Déconnexion: traces non effacées ($e)');
      }
    }
  }

  /// Best-effort : un brouillon qui résiste ne doit pas retenir la
  /// déconnexion, dont le reste importe davantage.
  Future<void> _oublierLesBrouillons() async {
    try {
      await Brouillons.instance.vider();
    } catch (e) {
      debugPrint('Déconnexion: brouillons non effacés ($e)');
    }
  }
}

/// Efface les mots de passe Matrix rangés sur l'appareil, ceux des comptes
/// passés compris. La connexion suivante relit le sien dans Supabase.
Future<void> effacerMotsDePasseMatrix(FlutterSecureStorage stockage) async {
  for (final cle in [...(await stockage.readAll()).keys]) {
    if (cle.startsWith('matrix_password_')) await stockage.delete(key: cle);
  }
}

/// Ce qu'il faut pour migrer un compte d'avant la dérivation.
class _Migration {
  const _Migration({
    required this.email,
    required this.ancienne,
    required this.secrets,
  });

  final String email;

  /// Le mot de passe tel quel : il ouvre encore le coffre, une dernière fois.
  final String ancienne;

  final SecretsDuMotDePasse secrets;
}
