import 'dart:async';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app/amorcage.dart';
import 'app/app.dart';
import 'app/router.dart';
import 'core/constants/supabase_constants.dart';
import 'core/rapports_plantage.dart';
import 'core/utils/erreur_de_lien.dart';
import 'data/providers/contenu_notifications.dart';
import 'data/providers/emoji_jaime.dart';
import 'data/providers/mode_theme.dart';
import 'data/providers/taille_texte.dart';
import 'data/services/fichiers_dechiffres.dart';
import 'data/services/lien_contact_entrant.dart';
import 'data/services/matrix_service.dart';
import 'data/services/notification_service.dart';
import 'data/services/partage_entrant.dart';
import 'data/services/presence_isolate.dart';
import 'data/services/push_service.dart';
import 'data/services/statut_presence.dart';
import 'services/auth_service.dart';

/// Argument passé par UnifiedPush quand il relance l'app, fermée, pour lui
/// remettre une notification poussée.
const _argArrierePlan = '--unifiedpush-bg';

/// Le tout début du démarrage, selon qui lance le processus. Rend faux pour un
/// réveil d'UnifiedPush, qui s'arrête là, et vrai pour l'application.
///
/// Réveil pour une notification poussée : l'app n'a pas d'interface et le
/// travail doit rester minimal. On n'initialise donc ni Supabase ni Matrix
/// (coûteux, et la base locale peut être tenue par un autre isolate) : la
/// charge utile suffit à afficher l'avis, le contenu sera montré à
/// l'ouverture de l'app.
@visibleForTesting
Future<bool> amorcer(
  List<String> args, {
  Future<void> Function() reveil = _reveilArrierePlan,
}) async {
  if (args.contains(_argArrierePlan)) {
    await reveil();
    return false;
  }
  // Annonce que l'application vit dans ce processus : l'isolate d'arrière-plan
  // s'en sert pour ne pas ouvrir un second client Matrix sur une base déjà
  // tenue. À poser avant tout service, et jamais pour le réveil ci-dessus, qui
  // n'est justement pas l'application. L'annonce le précédait : le réveil se
  // répondait à lui-même que l'application vivait, sans personne pour traiter
  // le message, et chaque notification poussée par UnifiedPush tombait sur
  // l'avis neutre (REMPART-59).
  PresenceIsolate.annoncer();
  return true;
}

Future<void> _reveilArrierePlan() async {
  await NotificationService.instance.init(demanderAutorisation: false);
  await PushService.instance.init();
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // Le .env doit être lu avant tout le reste : c'est lui qui porte l'adresse
  // du collecteur de plantages, et l'amorçage se déroule ensuite à l'intérieur
  // de la zone surveillée.
  await dotenv.load();

  await lancerAvecRapportsDePlantage(() => _demarrer(args));
}

Future<void> _demarrer(List<String> args) async {
  // Initialiser les données de locale pour le formatage des dates en français
  // (DateFormat.E('fr'), MMMd('fr')... dans les tuiles de conversation), sinon
  // LocaleDataException dès qu'une date localisée est formatée.
  await initializeDateFormatting('fr_FR');
  Intl.defaultLocale = 'fr_FR';

  if (!await amorcer(args)) return;

  // Ce qu'un usage interrompu a laissé en clair sur le disque.
  await effacerFichiersDechiffres();

  // La galerie de photos d'Android, et non l'explorateur de fichiers : par
  // défaut, `image_picker` demande au système un contenu quelconque, que
  // celui-ci confie à « Fichiers ». Le sélecteur de photos retombe de
  // lui-même sur l'explorateur là où il n'existe pas.
  final selecteurDePhotos = ImagePickerPlatform.instance;
  if (selecteurDePhotos is ImagePickerAndroid) {
    selecteurDePhotos.useAndroidPhotoPicker = true;
  }

  // Initialiser Supabase avec les valeurs du .env. Le schema PostgREST est
  // configurable (defaut `public`) : sur johnserver le projet vit dans le
  // schema `rempart`, sinon les .from('profiles')/.from('matrix_credentials')
  // tapent sur `public` (vide) -> PGRST205 « table introuvable ».
  await Supabase.initialize(
    url: dotenv.env['SUPABASE_URL']!,
    publishableKey: dotenv.env['SUPABASE_ANON_KEY'],
    postgrestOptions: PostgrestClientOptions(schema: SupabaseConstants.schema),
    authOptions: FlutterAuthClientOptions(
      detectSessionInUriPredicate: (lien) => lienDAuthentification(
        lien,
        Supabase.instance.client.auth.currentSession,
      ),
    ),
  );

  _ecouterReinitialisation();
  _ecouterRetraitDeLAppareil();

  // Photos, fichiers ou liens confiés par « Partager » depuis une autre
  // application (Android). Relevé dès maintenant : c'est peut-être lui qui a
  // lancé Rempart.
  PartageEntrant.instance.init();

  // Un lien de contact (code QR, lien partagé) peut aussi avoir lancé
  // Rempart : relevé de même, l'accueil l'ouvrira.
  unawaited(LienContactEntrant.instance.init());

  // Les services lourds (base Matrix, chiffrement, push) sont amorcés DERRIÈRE
  // l'écran de démarrage. Les attendre ici laissait l'écran noir plus d'une
  // seconde : Flutter ne dessine rien tant que `runApp` n'est pas appelé.
  // L'amorçage part maintenant, et travaille pendant que l'interface se monte.
  unawaited(Amorcage.futur);

  // Thème choisi lu AVANT le premier rendu : injecté après coup, il ferait
  // sauter l'app du clair au sombre sous les yeux de l'utilisateur.
  final modeTheme = await chargerModeTheme();

  // Même raison pour le contenu des notifications : lu avant que la première
  // notification puisse partir, sinon elle afficherait le texte d'un
  // utilisateur qui n'en veut pas.
  final contenuNotifications = await chargerContenuNotifications();
  final tailleTexte = await chargerTailleTexte();
  final emojiJaime = await chargerEmojiJaime();
  await StatutPresence.instance.charger();
  NotificationService.instance.afficherContenu = contenuNotifications;

  runApp(
    ProviderScope(
      overrides: [
        modeThemeProvider.overrideWith((ref) => modeTheme),
        contenuNotificationsProvider
            .overrideWith((ref) => contenuNotifications),
        tailleTexteProvider.overrideWith((ref) => tailleTexte),
        emojiJaimeProvider.overrideWith((ref) => emojiJaime),
      ],
      child: const RempartApp(),
    ),
  );
}

/// Retiré depuis « Appareils connectés » : on se déconnecte de tout, compte
/// compris, et il faudra le mot de passe (ou un QR) pour revenir.
void _ecouterRetraitDeLAppareil() {
  MatrixService.instance.surSessionRetiree = () async {
    // Avant tout : l'écran de connexion peut naître pendant la déconnexion.
    appareilRetireEnAttente = true;
    try {
      await AuthService(Supabase.instance.client).signOut();
    } catch (e) {
      // Hors ligne, la session locale est tout de même effacée.
      debugPrint('Appareil retiré: déconnexion incomplète ($e)');
    }
    MatrixService.instance.sessionRetireeTraitee();
    cleNavigateurRacine.currentContext?.go('/login');
  };
}

/// Ouvre l'écran de nouveau mot de passe quand le lien du courriel arrive.
///
/// Supabase se charge seul de lire l'adresse `fr.rempart-messenger.app://`
/// (ou le fragment de l'URL sur le web) et d'en tirer une session ; il ne
/// reste qu'à écouter l'événement. Sans cela, le lien ouvrait l'application
/// sur l'accueil, connecté, sans jamais demander le nouveau mot de passe :
/// exactement ce que la personne était venue faire.
///
/// L'écoute est montée ici, hors de l'arbre des écrans, parce que l'événement
/// peut survenir avant que le premier écran existe. Le routeur porte alors le
/// relais (`reinitialisationEnAttente`).
///
/// Un lien refusé arrive par le même flux, mais en ERREUR : un lien de
/// réinitialisation ne vaut qu'un temps et ne sert qu'une fois. Sans
/// `onError`, l'application s'ouvrait sans un mot, et l'exception, que
/// personne ne rattrapait, partait comme un plantage dans les rapports.
void _ecouterReinitialisation() {
  Supabase.instance.client.auth.onAuthStateChange.listen(
    (etat) {
      if (etat.event != AuthChangeEvent.passwordRecovery) return;
      reinitialisationEnAttente = true;
      final contexte = cleNavigateurRacine.currentContext;
      // Le contexte vient d'être relu à la clé du Navigator, il ne peut pas
      // être périmé : c'est celui qui existe à cet instant, ou rien.
      // ignore: use_build_context_synchronously
      if (contexte != null) contexte.go('/reinitialiser');
    },
    onError: (Object erreur) {
      // Le flux relaie aussi les pannes de la session elle-même (réseau coupé
      // pendant un renouvellement, session expirée) : absorbées ici comme le
      // reste, mais sans y voir un lien refusé (voir `erreurDeLien`).
      if (!erreurDeLien(erreur)) return;
      debugPrint('Lien de courriel refusé par Supabase : $erreur');
      // Connecté, on n'a que faire d'un lien de récupération : on ne déplace
      // personne hors de l'écran où il se trouve.
      if (Supabase.instance.client.auth.currentSession != null) return;
      lienPerimeEnAttente = true;
      final contexte = cleNavigateurRacine.currentContext;
      // ignore: use_build_context_synchronously
      if (contexte != null) contexte.go('/mot-de-passe-oublie');
    },
  );
}
