import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/services/partage_entrant.dart';
import '../presentation/screens/accueil_screen.dart';
import '../presentation/screens/auth/connexion_qr_screen.dart';
import '../presentation/screens/auth/login_screen.dart';
import '../presentation/screens/auth/mot_de_passe_oublie_screen.dart';
import '../presentation/screens/auth/register_screen.dart';
import '../presentation/screens/auth/reinitialiser_mot_de_passe_screen.dart';
import '../presentation/screens/bots/acces_bot_screen.dart';
import '../presentation/screens/bots/bot_directory_screen.dart';
import '../presentation/screens/bots/bots_hub_screen.dart';
import '../presentation/screens/bots/boutique_agents_screen.dart';
import '../presentation/screens/bots/my_bots_screen.dart';
import '../presentation/screens/chat/chat_screen.dart';
import '../presentation/screens/chat/new_chat_screen.dart';
import '../presentation/screens/chat/new_group_screen.dart';
import '../presentation/screens/conversations/archived_conversations_screen.dart';
import '../presentation/screens/conversations/demandes_screen.dart';
import '../presentation/screens/conversations/partager_screen.dart';
import '../presentation/screens/legal/conditions_utilisation_screen.dart';
import '../presentation/screens/legal/licences_screen.dart';
import '../presentation/screens/legal/politique_confidentialite_screen.dart';
import '../presentation/screens/presentation_screen.dart';
import '../presentation/screens/profile/add_members_screen.dart';
import '../presentation/screens/profile/group_info_screen.dart';
import '../presentation/screens/profile/modifier_profil_screen.dart';
import '../presentation/screens/profile/mon_code_screen.dart';
import '../presentation/screens/profile/user_info_screen.dart';
import '../presentation/screens/settings/appareils_screen.dart';
import '../presentation/screens/settings/changer_mot_de_passe_screen.dart';
import '../presentation/screens/settings/coffre_screen.dart';
import '../presentation/screens/settings/settings_screen.dart';
import '../presentation/screens/settings/utilisateurs_bloques_screen.dart';
import '../presentation/screens/splash/splash_screen.dart';

/// Le Navigator de l'application, atteignable de partout.
///
/// Sert à ouvrir une fenêtre depuis du code qui ne vit pas dans l'arbre des
/// écrans : l'écoute des demandes de vérification, par exemple, est montée
/// dans le `builder` de l'application, donc **au-dessus** du Navigator que
/// GoRouter crée. `showDialog` y cherchait un Navigator inexistant.
final cleNavigateurRacine = GlobalKey<NavigatorState>();

/// Vrai quand Supabase vient d'ouvrir une session de récupération (le lien
/// « mot de passe oublié » du courriel), jusqu'à ce que la personne ait choisi
/// son mot de passe ou renoncé. Posé par l'écoute montée dans `main`.
bool reinitialisationEnAttente = false;

/// La session ouverte quand ce lien est arrivé, nulle si personne n'était
/// connecté. Renoncer la rend : se déconnecter effacerait la messagerie de
/// l'appareil, les brouillons et les envois en attente.
Session? sessionAvantLien;

/// Le tri des liens fait pour Supabase (`detectSessionInUriPredicate`, qui
/// remplace le sien) : dernier moment, avant l'échange du code, où la session
/// d'avant est encore là.
bool lienDAuthentification(Uri lien, Session? courante) {
  final fragment = Uri.splitQueryString(lien.fragment);
  final authentifie = const [
    'access_token',
    'code',
    'error',
    'error_code',
    'error_description',
  ].any(
    (c) => lien.queryParameters.containsKey(c) || fragment.containsKey(c),
  );
  if (authentifie && !reinitialisationEnAttente) sessionAvantLien = courante;
  return authentifie;
}

/// Vrai quand Supabase vient de REFUSER un lien de courriel (périmé, ou déjà
/// servi) et que l'écran qui l'explique n'a pas encore été atteint. Même
/// relais que [reinitialisationEnAttente], pour la même raison : le lien peut
/// réveiller l'application avant que le routeur existe.
bool lienPerimeEnAttente = false;

/// Vrai quand cet appareil vient d'être retiré du compte et que l'écran de
/// connexion ne l'a pas encore dit. Posé par `main`, lu par cet écran.
bool appareilRetireEnAttente = false;

/// Où mener qui demande [lieu] : null pour l'y laisser.
String? redirection(String lieu, {required bool connecte}) {
  final isLoggedIn = connecte;
  // `/connexion-qr` compte parmi les pages d'authentification : s'y
  // connecter est justement ce qu'on y vient faire, et la garde y
  // renverrait sinon vers `/login` en boucle.
  final isAuthRoute = lieu == '/login' ||
      lieu == '/register' ||
      lieu == '/connexion-qr' ||
      lieu == '/mot-de-passe-oublie';

  // La réinitialisation arrive avec une session ouverte, celle que le lien
  // du courriel vient de créer : la garde « connecté donc accueil » l'en
  // chasserait avant même qu'elle s'affiche. C'est la seule page qui se
  // visite justement parce qu'on est connecté sans connaître son mot de
  // passe.
  // Déconnecté entre-temps (appareil retiré), plus personne à retenir.
  if (!isLoggedIn) reinitialisationEnAttente = false;
  if (lieu == '/reinitialiser') return null;
  // Le lien du courriel peut réveiller l'application avant que le routeur
  // existe : la première navigation venue atterrit alors ici. Et toute autre
  // ensuite : l'écran de démarrage, prêt après le lien, menait sur la liste
  // sans que le mot de passe ait été demandé (REMPART-124).
  if (reinitialisationEnAttente) return '/reinitialiser';
  // Seul le lien « mot de passe oublié » arrive par courriel : un lien
  // refusé ramène donc à sa demande, avec l'explication. Connecté, on n'a
  // que faire d'un lien de récupération, et la suite mène à l'accueil.
  if (lienPerimeEnAttente) {
    lienPerimeEnAttente = false;
    if (!isLoggedIn) return '/mot-de-passe-oublie?lien=perime';
  }
  // Sur le web, ce refus revient dans l'adresse (`#error=…`), que le routeur
  // lit comme une page : la personne tombait sur « Page non trouvée ».
  if (lieu.startsWith('/error=')) return '/';
  final isSplash = lieu == '/';

  // Splash screen - pas de redirection
  if (isSplash) return null;

  // Non connecté et pas sur une page auth -> rediriger vers login
  if (!isLoggedIn && !isAuthRoute) {
    return '/login';
  }

  // Connecté et sur une page auth -> rediriger vers home
  if (isLoggedIn && isAuthRoute) {
    return '/home';
  }

  return null;
}

/// Provider pour le router
final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    navigatorKey: cleNavigateurRacine,
    initialLocation: '/',
    debugLogDiagnostics: true,

    // Redirection basée sur l'état d'authentification
    redirect: (context, state) => redirection(
      state.matchedLocation,
      connecte: Supabase.instance.client.auth.currentSession != null,
    ),

    routes: [
      // Splash
      GoRoute(
        path: '/',
        name: 'splash',
        builder: (context, state) => const SplashScreen(),
      ),

      // Auth
      GoRoute(
        path: '/login',
        name: 'login',
        builder: (context, state) => const LoginScreen(),
      ),
      GoRoute(
        path: '/mot-de-passe-oublie',
        name: 'mot-de-passe-oublie',
        builder: (context, state) => MotDePasseOublieScreen(
          lienPerime: state.uri.queryParameters['lien'] == 'perime',
        ),
      ),
      GoRoute(
        path: '/reinitialiser',
        name: 'reinitialiser',
        builder: (context, state) => const ReinitialiserMotDePasseScreen(),
      ),
      GoRoute(
        path: '/register',
        name: 'register',
        builder: (context, state) => const RegisterScreen(),
      ),
      GoRoute(
        path: '/connexion-qr',
        name: 'connexion-qr',
        builder: (context, state) => const ConnexionQrScreen(),
      ),

      // Home (redirige vers conversations)
      GoRoute(
        path: '/home',
        name: 'home',
        builder: (context, state) => const AccueilScreen(),
      ),

      // Conversations
      GoRoute(
        path: '/conversations',
        name: 'conversations',
        builder: (context, state) => const AccueilScreen(),
      ),

      // Chat
      GoRoute(
        path: '/chat/:conversationId',
        name: 'chat',
        builder: (context, state) {
          final conversationId = state.pathParameters['conversationId']!;
          return ChatScreen(
            conversationId: conversationId,
            partage: state.extra as Partage?,
          );
        },
      ),

      // Nouveau chat
      GoRoute(
        path: '/new-chat',
        name: 'new-chat',
        builder: (context, state) => const NewChatScreen(),
      ),

      // Nouveau groupe
      GoRoute(
        path: '/new-group',
        name: 'new-group',
        builder: (context, state) => const NewGroupScreen(),
      ),

      // Fiche publique d'une personne (nom touché dans l'en-tête d'un
      // tête-à-tête, ou membre d'un groupe). Le mxid contient « @ » et « : » :
      // il voyage encodé dans le chemin.
      GoRoute(
        path: '/user/:mxid',
        name: 'user',
        builder: (context, state) => UserInfoScreen(
          mxid: Uri.decodeComponent(state.pathParameters['mxid']!),
        ),
      ),

      // Fiche d'un groupe (nom touché dans l'en-tête d'une conversation de
      // groupe).
      GoRoute(
        path: '/group/:roomId',
        name: 'group',
        builder: (context, state) => GroupInfoScreen(
          roomId: Uri.decodeComponent(state.pathParameters['roomId']!),
        ),
      ),

      // Ajout de membres à un groupe existant.
      GoRoute(
        path: '/group/:roomId/add',
        name: 'group-add',
        builder: (context, state) => AddMembersScreen(
          roomId: Uri.decodeComponent(state.pathParameters['roomId']!),
        ),
      ),

      // Choix : ses propres bots ou ceux fournis avec l'app
      GoRoute(
        path: '/bots',
        name: 'bots',
        builder: (context, state) => BotsHubScreen(
          decouverte: state.uri.queryParameters['decouverte'] == '1',
        ),
      ),

      // Présentation de Rempart, à la première ouverture d'un compte
      GoRoute(
        path: '/presentation',
        name: 'presentation',
        builder: (context, state) => const PresentationScreen(),
      ),

      // Mes bots (création/gestion, à la BotFather)
      GoRoute(
        path: '/my-bots',
        name: 'my-bots',
        builder: (context, state) => const MyBotsScreen(),
      ),
      GoRoute(
        path: '/my-bots/:botId/acces',
        name: 'acces-bot',
        builder: (context, state) =>
            AccesBotScreen(botId: state.pathParameters['botId']!),
      ),

      // Boutique à agents : commander un agent sur mesure
      GoRoute(
        path: '/boutique-agents',
        name: 'boutique-agents',
        builder: (context, state) => const BoutiqueAgentsScreen(),
      ),

      // Annuaire des bots publics (découverte)
      GoRoute(
        path: '/bot-directory',
        name: 'bot-directory',
        builder: (context, state) => const BotDirectoryScreen(),
      ),

      GoRoute(
        path: '/profil/modifier',
        name: 'modifier-profil',
        builder: (context, state) => const ModifierProfilScreen(),
      ),

      GoRoute(
        path: '/mon-code',
        name: 'mon-code',
        builder: (context, state) => const MonCodeScreen(),
      ),

      // Settings
      GoRoute(
        path: '/settings',
        name: 'settings',
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/settings/appareils',
        name: 'appareils',
        builder: (context, state) => const AppareilsScreen(),
      ),
      GoRoute(
        path: '/settings/mot-de-passe',
        name: 'mot-de-passe',
        builder: (context, state) => const ChangerMotDePasseScreen(),
      ),
      GoRoute(
        path: '/settings/coffre',
        name: 'coffre',
        builder: (context, state) => const CoffreScreen(),
      ),
      GoRoute(
        path: '/settings/bloques',
        name: 'bloques',
        builder: (context, state) => const UtilisateursBloquesScreen(),
      ),
      GoRoute(
        path: '/legal/conditions',
        name: 'conditions',
        builder: (context, state) => const ConditionsUtilisationScreen(),
      ),
      GoRoute(
        path: '/legal/confidentialite',
        name: 'confidentialite',
        builder: (context, state) => const PolitiqueConfidentialiteScreen(),
      ),
      GoRoute(
        path: '/legal/licences',
        name: 'licences',
        builder: (context, state) => const LicencesScreen(),
      ),

      // Archives
      GoRoute(
        path: '/archives',
        name: 'archives',
        builder: (context, state) => const ArchivedConversationsScreen(),
      ),

      // « Envoyer à… » : ce qu'une autre application vient de partager
      GoRoute(
        path: '/partager',
        name: 'partager',
        builder: (context, state) => const PartagerScreen(),
      ),

      // Demandes de message : invitations d'inconnus
      GoRoute(
        path: '/demandes',
        name: 'demandes',
        builder: (context, state) => const DemandesScreen(),
      ),
    ],

    // Page d'erreur
    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.error_outline,
              size: 64,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(
              'Page non trouvée',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(state.uri.toString()),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () => context.go('/'),
              child: const Text("Retour à l'accueil"),
            ),
          ],
        ),
      ),
    ),
  );
});
