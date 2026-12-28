import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:path_provider/path_provider.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/theme.dart';
import '../../../core/fichiers_entrants.dart';
import '../../../core/mouvement.dart';
import '../../../core/plateforme.dart';
import '../../../core/telechargement.dart';
import '../../../core/utils/activite.dart';
import '../../../core/utils/brouillon.dart';
import '../../../core/utils/fil_retenu.dart';
import '../../../core/utils/groupe_album.dart';
import '../../../core/utils/nom_utilisateur.dart';
import '../../../core/utils/recherche_conversation.dart';
import '../../../core/utils/reponse_bouton.dart';
import '../../../data/models/bot.dart';
import '../../../data/models/matrix_extensions.dart';
import '../../../data/models/user_bot.dart';
import '../../../data/providers/emoji_jaime.dart';
import '../../../data/providers/providers.dart';
import '../../../data/services/brouillons.dart';
import '../../../data/services/cache_medias.dart';
import '../../../data/services/client_rempart.dart';
import '../../../data/services/compression_image.dart';
import '../../../data/services/compression_video.dart';
import '../../../data/services/enregistreur_vocal.dart';
import '../../../data/services/fichier_en_flux.dart';
import '../../../data/services/fil_stable.dart';
import '../../../data/services/lecteur_vocal.dart';
import '../../../data/services/lecture_voix.dart';
import '../../../data/services/matrix_service.dart' show EnvoiInterrompu;
import '../../../data/services/notification_service.dart';
import '../../../data/services/partage_entrant.dart';
import '../../../data/services/reinitialisation_e2e.dart';
import '../../../data/services/statut_presence.dart';
import '../../widgets/adaptive/adaptive.dart';
import '../../widgets/bots/configuration_bot.dart';
import '../../widgets/chat/apercu_fichier.dart';
import '../../widgets/chat/choix_emoji.dart';
import '../../widgets/chat/feuille_legende.dart';
import '../../widgets/chat/glisser_pour_repondre.dart';
import '../../widgets/chat/indicateur_activite.dart';
import '../../widgets/chat/informations_message.dart';
import '../../widgets/chat/lecteur_video.dart';
import '../../widgets/chat/message_bubble.dart';
import '../../widgets/chat/message_input.dart';
import '../../widgets/chat/panneau_agent.dart';
import '../../widgets/chat/selection_texte.dart';
import '../../widgets/chat/visionneuse_image.dart';
import '../../widgets/common/avatar_anime.dart';
import '../../widgets/common/deleted_account_badge.dart';
import '../../widgets/common/encryption_badge.dart';
import '../../widgets/common/fond_rempart.dart';
import '../../widgets/common/user_avatar.dart';

/// Origine d'une pièce jointe proposée à l'utilisateur.
enum _SourcePieceJointe { galerie, camera, video, fichier }

/// Écran de chat pour une room Matrix
/// Largeur au-delà de laquelle le fil cesse de s'étirer et se centre.
///
/// Un écran de bureau n'est pas un grand téléphone : au-delà, on ne gagne
/// plus rien à écarter les bulles, on ne fait que forcer l'oeil à traverser
/// la fenêtre pour suivre un échange. Le reste de l'écran sert déjà, c'est la
/// liste des conversations à gauche.
const _largeurMaxFil = 1100.0;

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({
    required this.conversationId,
    this.enPanneau = false,
    this.partage,
    super.key,
  });

  final String conversationId;

  /// Ce qu'une autre application vient de partager vers cette conversation
  /// (voir `PartagerScreen`) : les fichiers ouvrent l'aperçu d'envoi, un
  /// texte seul attend dans la barre de saisie.
  final Partage? partage;

  /// Vrai quand l'écran occupe le panneau de droite, à côté de la liste, et
  /// non toute la fenêtre : le retour ferme alors la conversation au lieu de
  /// naviguer vers un accueil déjà affiché, où le bouton semblerait mort.
  final bool enPanneau;

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  // Scroll par index (et non par offset) : sauter à un message depuis la
  // recherche exige de viser sa position, or les bulles ont des hauteurs
  // variables et ne sont construites qu'à l'approche de l'écran.
  final _itemScrollController = ItemScrollController();
  // Les positions visibles disent quand on approche des messages anciens,
  // seul moment où il faut aller en chercher davantage.
  final _itemPositionsListener = ItemPositionsListener.create();
  final _searchController = TextEditingController();
  final _focusRecherche = FocusNode();

  /// Le texte de la barre de saisie : le brouillon laissé ici, ou un lien
  /// partagé seul, et ce qu'on a tapé devient la légende d'une pièce jointe.
  /// Rempli par [_restaurerSaisie].
  late final _saisie = TextEditingController();

  /// Le focus de la barre de saisie, tenu ici : « Répondre » doit ouvrir le
  /// clavier sur la citation, et la barre ne sait pas d'où vient la citation
  /// (un brouillon remis à l'ouverture ne doit rien ouvrir).
  late final _focusSaisie = FocusNode();
  matrix.Event? _replyTo;
  matrix.Timeline? _timeline;

  /// Vrai pendant une demande d'historique, pour ne pas en lancer dix.
  bool _chargementHistorique = false;

  /// Bulles à l'écran, l'unité de la liste et de ses positions : un album de
  /// dix photos en fait une seule. Comparée à un nombre de messages, la
  /// position n'atteignait jamais le haut, et la suite n'était plus demandée
  /// (REMPART-111).
  int _bulles = 0;

  /// La dernière demande a échoué : la suite se redemande à la main.
  bool _echecHistorique = false;

  /// Pages d'affilée qui n'ont rien ajouté à l'écran (réactions, corrections).
  /// Au-delà de la borne, on cesse de les enchaîner tout seul. Une page de
  /// messages déjà connus, dont le jeton recule, n'en est pas.
  int _pagesVides = 0;
  static const _pagesVidesMax = 10;
  static const _nonLisibles =
      'Les messages plus anciens ne sont pas lisibles sur cet appareil';

  /// Le message le plus récent est à l'écran : le panneau d'un agent se
  /// déplie, il se replie quand on remonte l'historique.
  bool _auBasDuFil = true;

  /// Dernier événement pour lequel un accusé de lecture est parti.
  ///
  /// La timeline notifie très souvent ; sans ce garde, chaque frappe et chaque
  /// reçu déclencherait un aller-retour réseau de plus.
  String? _dernierLu;

  /// Recherche dans la conversation : la barre du haut devient un champ de
  /// saisie et la liste n'affiche plus que les messages correspondants.
  bool _isSearching = false;
  String _searchQuery = '';

  /// Messages présents quand on a quitté le bas du fil, `null` tant qu'on y
  /// est, et nombre de ceux retenus depuis (voir [filRetenu]).
  Set<String>? _connus;
  int _retenus = 0;

  /// Ce salon attend sa réparation : un message peut y manquer (REMPART-115).
  late final _reparation = ref.read(matrixServiceProvider).reparationFil;
  bool _aReparer = false;

  /// Messages chiffrés déjà retentés pendant la recherche en cours.
  final _retentes = <String>{};

  /// Vrai pendant que la recherche remonte l'historique, palier par palier.
  bool _balayageEnCours = false;

  /// Demande d'arrêt du balayage (bouton « Arrêter »), levée par « Reprendre ».
  bool _balayageArrete = false;

  /// Message visé par le dernier saut depuis la recherche, mis en évidence le
  /// temps que l'œil le retrouve dans le fil.
  String? _highlightedEventId;
  Timer? _highlightTimer;

  /// Envoi de pièce jointe en cours (upload + chiffrement peuvent durer).
  bool _envoiPieceJointe = false;

  /// Où en est un envoi groupé, pour le bandeau ; null pour un seul média.
  String? _etapeEnvoi;

  /// Part téléversée du document en cours (`FichierSurDisque`), de 0 à 1,
  /// pour la barre du bandeau ; null quand rien ne se mesure.
  double? _progressionEnvoi;

  /// Fichiers collés ou déposés dans le navigateur ; sans effet ailleurs.
  late final void Function() _arreterFichiersEntrants;

  /// Des fichiers glissés survolent la page : le voile « Déposer » s'affiche.
  bool _survolDepot = false;
  Timer? _finSurvol;

  late final AppLifecycleListener _retour;

  /// Retour à l'écran : ce qui est arrivé entre-temps est maintenant lu, et
  /// sa notification n'a plus lieu d'être.
  void _auRetour() {
    if (NotificationService.instance.roomOuverte == widget.conversationId) {
      unawaited(
        NotificationService.instance.effacerNotification(widget.conversationId),
      );
    }
    unawaited(_marquerCommeLu());
  }

  @override
  void initState() {
    super.initState();
    _restaurerSaisie();
    _saisie.addListener(_surSaisie);
    // Le brouillon est écrit sans attendre son délai quand l'application
    // quitte l'écran : passée en arrière-plan, elle peut être tuée sans que
    // rien ne la prévienne.
    _retour = AppLifecycleListener(
      onResume: _auRetour,
      onInactive: _enregistrerBrouillon,
    );
    // Pas de notification pour la conversation qu'on est en train de lire.
    NotificationService.instance.ouvrirConversation(
      widget.conversationId,
      this,
    );
    _itemPositionsListener.itemPositions.addListener(_surDefilement);
    _reparation?.restants.addListener(_surReparation);
    _aReparer = _attendReparation();
    _initTimeline();
    _arreterFichiersEntrants = ecouterFichiersEntrants(
      surFichiers: (lecture) => unawaited(_accueillirFichiersEntrants(lecture)),
      surSurvol: _surSurvolDepot,
    );
    if (widget.partage case final partage?) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _accueillirPartage(partage),
      );
    }
  }

  @override
  void dispose() {
    NotificationService.instance.fermerConversation(this);
    // Le lecteur des vocaux vit hors des bulles : il continuerait sinon de
    // jouer une conversation qu'on a quittée.
    unawaited(LecteurVocal.instance.arreter());
    unawaited(LectureVoix.instance.arreter());
    _itemPositionsListener.itemPositions.removeListener(_surDefilement);
    _reparation?.restants.removeListener(_surReparation);
    _retour.dispose();
    _arreterFichiersEntrants();
    _finSurvol?.cancel();
    _highlightTimer?.cancel();
    _searchController.dispose();
    _focusRecherche.dispose();
    // Sortie de la conversation : le texte commencé est déjà retenu, il ne
    // reste qu'à l'écrire sur l'appareil.
    _saisie.removeListener(_surSaisie);
    _enregistrerBrouillon();
    _saisie.dispose();
    _focusSaisie.dispose();
    _timeline?.cancelSubscriptions();
    super.dispose();
  }

  bool _attendReparation() =>
      _reparation?.restants.value
          .contains(matrix.RoomId(widget.conversationId)) ??
      false;

  void _surReparation() {
    final attend = _attendReparation();
    if (!mounted || attend == _aReparer) return;
    setState(() => _aReparer = attend);
    if (attend) return;
    if (_reparation!.completes.contains(matrix.RoomId(widget.conversationId))) {
      unawaited(_rouvrirLeFil());
    } else if ((_timeline?.events.length ?? 0) < 20) {
      unawaited(_chargerPlusHistorique());
    }
  }

  /// La liste gardée vient d'être complétée : le fil ouvert est à relire.
  Future<void> _rouvrirLeFil() async {
    _timeline?.cancelSubscriptions();
    await _initTimeline();
    await _revenirEnBas();
  }

  /// Ce que la barre de saisie porte à l'ouverture.
  ///
  /// Un texte partagé par une autre application passe devant : c'est
  /// l'intention du moment, et il devient à son tour le brouillon. Sinon, le
  /// message commencé ici, curseur en fin de texte pour reprendre la phrase là
  /// où on l'a laissée.
  void _restaurerSaisie() {
    final partage = widget.partage;
    final partageTexte = partage != null && partage.fichiers.isEmpty
        ? partage.texte
        : null;
    final texte =
        partageTexte ?? Brouillons.instance.pour(widget.conversationId)?.texte;
    if (texte == null || texte.isEmpty) return;
    _saisie.value = TextEditingValue(
      text: texte,
      selection: TextSelection.collapsed(offset: texte.length),
    );
    // Le texte partagé devient le brouillon tout de suite, à la place de celui
    // qu'il remplace dans la barre : sans cela, la citation du brouillon écarté
    // se posait au-dessus d'un lien qui n'y répondait pas, et le lien
    // disparaissait en quittant la conversation, le brouillon d'avant n'ayant
    // jamais changé.
    if (partageTexte != null) {
      Brouillons.instance.definir(
        widget.conversationId,
        Brouillon(texte: partageTexte),
      );
    }
  }

  /// Le message cité que le brouillon gardait, remis au-dessus de la saisie.
  ///
  /// Il se cherche par son identifiant (la base locale, puis le serveur) :
  /// l'événement lui-même ne se garde pas, et il peut être plus ancien que ce
  /// que le fil a chargé. Sans texte, pas de citation à remettre : vider le
  /// champ efface le brouillon tout entier.
  Future<void> _restaurerCitation() async {
    final id = Brouillons.instance.pour(widget.conversationId)?.reponseA;
    final room = ref.read(roomProvider(widget.conversationId));
    if (id == null || room == null || _saisie.text.trim().isEmpty) return;
    try {
      final cite = await room.getEventById(matrix.EventId(id));
      // `_replyTo` déjà posé : on a répondu à un autre message entre-temps,
      // c'est ce choix-là qui vaut.
      if (!mounted || cite == null || _replyTo != null) return;
      setState(() => _replyTo = cite);
    } catch (e) {
      debugPrint('ChatScreen: citation du brouillon introuvable ($e)');
    }
  }

  /// Le texte tapé devient le brouillon de cette conversation, effacé dès que
  /// le champ est vide : envoi, légende d'une pièce jointe, ou champ vidé à la
  /// main. Rien ne part au serveur, le brouillon ne vit que sur l'appareil.
  void _surSaisie() {
    Brouillons.instance.definir(
      widget.conversationId,
      Brouillon(texte: _saisie.text, reponseA: _replyTo?.eventId),
    );
  }

  void _enregistrerBrouillon() {
    unawaited(Brouillons.instance.enregistrerMaintenant());
  }

  void _ouvrirRecherche() {
    setState(() => _isSearching = true);
    // `autofocus` ne suffit pas : avec l'accessibilité, le navigateur a donné le
    // focus à la loupe, réutilisée pour « Fermer la recherche ».
    _focusRecherche.requestFocus();
  }

  void _fermerRecherche() {
    _searchController.clear();
    _balayageArrete = true;
    _retentes.clear();
    setState(() {
      _isSearching = false;
      _searchQuery = '';
    });
  }

  /// Ce que la recherche a lu pour l'instant : tout, une partie, ou en cours.
  ///
  /// Une lecture interrompue par le réseau est « arrêtée » comme celle que
  /// l'utilisateur stoppe : dans les deux cas il reste de l'historique.
  EtatRecherche get _etatRecherche {
    if (_balayageEnCours) return EtatRecherche.enCours;
    // Fil pas encore ouvert : rien n'a été lu, surtout pas tout.
    final timeline = _timeline;
    return (timeline == null || timeline.canRequestHistory)
        ? EtatRecherche.arretee
        : EtatRecherche.complete;
  }

  /// Date du plus ancien message lu, `null` quand rien n'est chargé.
  DateTime? get _plusAncienLu {
    final events = _timeline?.events;
    return (events == null || events.isEmpty)
        ? null
        : events.last.originServerTs;
  }

  /// Remonte la conversation par paliers tant que la recherche dure.
  ///
  /// Sans cela, la recherche ne voyait que les messages déjà chargés (50 à
  /// l'ouverture, plus ce que le défilement avait tiré) et répondait « aucun
  /// message » dès que le mot cherché était plus vieux que l'écran.
  ///
  /// Le déchiffrement reste sur l'appareil : on tire l'historique comme le
  /// défilement le fait, et on filtre en local. La recherche serveur de
  /// Matrix, elle, ne lit que les salons en clair.
  void _relancerBalayage() {
    _balayageArrete = false;
    // Une boucle déjà en place reprend d'elle-même : en lancer une seconde
    // ferait deux demandes d'historique en parallèle.
    if (_balayageEnCours) return;
    setState(() => _balayageEnCours = true);
    unawaited(_balayer());
  }

  Future<void> _balayer() async {
    while (mounted && _isSearching && !_balayageArrete) {
      final timeline = _timeline;
      if (timeline == null || !timeline.canRequestHistory) break;
      // Un autre chargement est en route (défilement, saut vers un message
      // cité) : on l'attend. Sans cela la recherche s'arrêtait là, ou tournait
      // à vide sans jamais rendre la main au réseau.
      if (_chargementHistorique || timeline.isRequestingHistory) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        continue;
      }
      // Un palier qui échoue (réseau) laisse la recherche « arrêtée », jamais
      // « complète » : on ne doit pas conclure sur ce qu'on n'a pas lu.
      if (!await _chargerPlusHistorique()) break;
      if (!mounted) return;
    }
    await _reprendreIllisibles();
    if (mounted) setState(() => _balayageEnCours = false);
  }

  /// Retente les messages restés chiffrés. Le SDK ne déchiffre pas de
  /// lui-même ceux qu'il relit de la base, même quand la clé est arrivée depuis,
  /// et un échec la demande à la sauvegarde. Quand elle arrive, le fil se
  /// redessine et la recherche les reprend.
  Future<void> _reprendreIllisibles() async {
    final timeline = _timeline;
    final chiffrement = timeline?.room.client.encryption;
    if (timeline == null || chiffrement == null) return;
    final restes = timeline.events
        .where(
          (e) =>
              e.type == matrix.EventTypes.Encrypted &&
              !e.redacted &&
              _retentes.add(e.eventId),
        )
        .toList();
    for (final reste in restes) {
      final clair = await chiffrement.decryptRoomEvent(
        reste,
        store: true,
        updateType: matrix.EventUpdateType.history,
      );
      if (!mounted) return;
      if (clair.type == matrix.EventTypes.Encrypted) continue;
      final i = timeline.events.indexWhere((e) => e.eventId == reste.eventId);
      if (i < 0) continue;
      timeline.events[i] = clair;
    }
  }

  /// Messages lus de la conversation qu'on ne sait pas déchiffrer.
  int get _illisibles => _messages()
      .where((e) => e.type == matrix.EventTypes.Encrypted && !e.redacted)
      .length;

  /// Le texte cherché a changé : on lit l'historique, ou on cesse si le champ
  /// est vide (la liste montre alors tout le fil).
  void _surRecherche(String valeur) {
    setState(() => _searchQuery = valeur);
    if (valeur.trim().isEmpty) {
      _balayageArrete = true;
    } else {
      _relancerBalayage();
    }
  }

  /// Messages affichables de la conversation (hors événements système).
  ///
  /// Les éditions (`m.replace`) sont écartées : elles ne sont pas des messages
  /// mais le nouveau contenu d'un message existant, appliqué au rendu par
  /// `getDisplayEvent`. Les laisser passer affichait une bulle de plus.
  List<matrix.Event> _messages() {
    final rejointLe = _rejointLe();
    return _timeline?.events
            .where(
              (e) =>
                  (e.type == matrix.EventTypes.Message ||
                      e.type == matrix.EventTypes.Encrypted ||
                      e.type == matrix.EventTypes.Sticker) &&
                  !e.estUneEdition &&
                  !_illisibleAvantArrivee(e, rejointLe),
            )
            .toList() ??
        [];
  }

  /// Des messages chargés ne sont pas montrés faute de pouvoir les lire.
  bool _messagesMasques() {
    final rejointLe = _rejointLe();
    return _timeline?.events.any(
          (e) => _illisibleAvantArrivee(e, rejointLe),
        ) ??
        false;
  }

  /// Instant où l'on a rejoint la conversation, ou `null` si l'événement
  /// d'arrivée n'est pas dans l'historique chargé.
  ///
  /// On le cherche dans la timeline et non dans l'état de la room : le SDK
  /// range les événements de membre à part (`_roomMembersBox`) et `postLoad`
  /// ne les remonte pas, si bien que `getState(RoomMember, moi)` est vide au
  /// démarrage. Ce n'est pas gênant : tant qu'on n'a pas remonté jusqu'à son
  /// arrivée, on n'a pas non plus atteint les messages d'avant.
  ///
  /// Un changement de nom ou d'avatar réécrit lui aussi l'événement de membre,
  /// d'où le test sur l'état précédent : seule une vraie arrivée compte.
  DateTime? _rejointLe() {
    final timeline = _timeline;
    final moi = timeline?.room.client.userID;
    if (timeline == null || moi == null) return null;
    // La timeline va du plus récent au plus ancien : la première arrivée
    // rencontrée est la dernière en date, celle qui vaut.
    for (final event in timeline.events) {
      if (event.type == matrix.EventTypes.RoomMember &&
          event.stateKey == moi &&
          event.content['membership'] == 'join' &&
          event.prevContent?['membership'] != 'join') {
        return event.originServerTs;
      }
    }
    return null;
  }

  /// Vrai pour un message chiffré qu'on ne saura jamais lire, et dont on sait
  /// pourquoi.
  ///
  /// Deux coupures, de même nature :
  ///
  /// - **avant notre arrivée** dans la conversation : la clé de session n'a
  ///   jamais été partagée avec nous et ne le sera jamais ;
  /// - **avant une réinitialisation du coffre sans clé de récupération** : les
  ///   clés d'alors n'existent plus nulle part.
  ///
  /// Dans les deux cas, empiler ces bulles n'apprend rien et se lit comme une
  /// panne. On ne masque que celles-là : un échec de déchiffrement postérieur,
  /// lui, signale un vrai problème de clés et doit rester visible.
  bool _illisibleAvantArrivee(matrix.Event event, DateTime? rejointLe) {
    if (event.messageType != matrix.MessageTypes.BadEncrypted) return false;
    if (ReinitialisationE2e.avantLaCoupure(event.originServerTs)) return true;
    return rejointLe != null && event.originServerTs.isBefore(rejointLe);
  }

  /// Texte réellement à l'écran pour un événement : le corps d'origine avec
  /// ses modifications appliquées.
  ///
  /// La liste ne contient que les messages d'origine (les `m.replace` en sont
  /// filtrées), donc sans cette résolution on manipulerait la version d'avant
  /// correction : copier, rechercher et rouvrir l'édition doivent tous porter
  /// sur le texte affiché.
  String _texteAffiche(matrix.Event event) {
    final timeline = _timeline;
    return (timeline == null ? event : event.getDisplayEvent(timeline))
        .plaintextBody;
  }

  /// Un message qui se lit à voix haute : du texte, pas un média dont le
  /// corps serait le nom de fichier.
  bool _lisibleAVoixHaute(matrix.Event event) =>
      !event.redacted &&
      const {
        matrix.MessageTypes.Text,
        matrix.MessageTypes.Notice,
        matrix.MessageTypes.Emote,
      }.contains(event.messageType) &&
      _texteAffiche(event).trim().isNotEmpty;

  bool _enLecture(matrix.Event event) =>
      LectureVoix.instance.enCours.value == event.eventId;

  void _basculerLecture(matrix.Event event) {
    final lecture = LectureVoix.instance;
    unawaited(
      _enLecture(event)
          ? lecture.arreter()
          : lecture.lire(event.eventId, _texteAffiche(event)),
    );
  }

  /// Ne garde que les messages contenant la recherche. On filtre sur
  /// `plaintextBody` (corps déchiffré, celui qu'affiche la bulle) : chercher
  /// dans `body` raterait tout message chiffré.
  List<matrix.Event> _filtrerRecherche(List<matrix.Event> events) {
    final recherche = pourRecherche(_searchQuery.trim());
    if (recherche.isEmpty) return events;
    // Chercher dans le texte réellement affiché : après une modification,
    // c'est le nouveau libellé que l'utilisateur a sous les yeux et donc
    // celui qu'il retape.
    return events
        .where((e) => pourRecherche(_texteAffiche(e)).contains(recherche))
        .toList();
  }

  /// Quitte la recherche et replace le message choisi dans son contexte.
  Future<void> _sauterAuMessage(matrix.Event event) =>
      _sauterAId(event.eventId);

  /// Remonte au message cité, en chargeant l'historique s'il le faut.
  ///
  /// Branché sur la citation affichée au-dessus d'une réponse : c'est le seul
  /// chemin pour retrouver ce à quoi on répondait, une conversation active
  /// repoussant vite l'original hors de l'écran.
  ///
  /// Le chargement est la moitié qui compte : seuls les derniers messages sont
  /// en mémoire à l'ouverture, donc citer un message d'hier vise presque
  /// toujours un événement absent de la liste. Sans la boucle ci-dessous,
  /// l'appui ne ferait rien, ce qui se lit comme une panne.
  Future<void> _remonterALaCitation(matrix.Event reponse) async {
    final vise = reponse.inReplyToEventId(includingFallback: false);
    if (vise == null) return;

    for (var essai = 0; essai < 10; essai++) {
      if (_messages().any((e) => e.eventId == vise)) {
        await _sauterAId(vise);
        return;
      }
      final avant = _timeline?.events.length ?? 0;
      await _chargerPlusHistorique();
      if (!mounted) return;
      // Rien de nouveau : soit le début de la conversation est atteint, soit
      // un chargement déclenché par le défilement tient déjà la place. Dans
      // les deux cas, insister ne donnerait rien de plus.
      if ((_timeline?.events.length ?? 0) == avant) break;
    }

    // Se taire laisserait croire à un appui non pris en compte.
    _signaler('Message introuvable, trop loin dans la conversation');
  }

  Future<void> _sauterAId(String eventId) async {
    // L'index est celui du fil complet, pas de la liste filtrée.
    final index = grouperParAlbum(_messages())
        .indexWhere((groupe) => groupe.any((e) => e.eventId == eventId));
    _connus = null;
    _fermerRecherche();
    if (index < 0) return;

    // Sortir de la recherche reconstruit la liste : sans attendre la frame,
    // le scroll viserait encore l'ancienne (celle des résultats).
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_itemScrollController.isAttached) return;

    // Un peu au-dessus du bord : le message atterrit dans la zone lisible,
    // avec ce qui l'entoure. Sans animations, on y saute au lieu d'y glisser.
    if (animationsReduites(context)) {
      _itemScrollController.jumpTo(index: index, alignment: 0.35);
      return;
    }
    await _itemScrollController.scrollTo(
      index: index,
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOut,
      alignment: 0.35,
    );
    _mettreEnEvidence(eventId);
  }

  void _mettreEnEvidence(String eventId) {
    _highlightTimer?.cancel();
    setState(() => _highlightedEventId = eventId);
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _highlightedEventId = null);
      }
    });
  }

  /// Pose l'accusé de lecture sur le dernier message réellement affiché.
  ///
  /// `room.lastEvent` ne convient pas : la sync le laisse parfois vide, ou sur
  /// un événement de remplacement le temps qu'elle le rafraîchisse. L'accusé
  /// partait alors sur un identifiant que le serveur refuse, et comme l'appel
  /// n'était pas attendu, l'erreur disparaissait sans trace : les messages
  /// restaient comptés non lus alors que la conversation était ouverte.
  ///
  /// On prend donc le dernier événement synchronisé de la timeline, celui que
  /// l'utilisateur a sous les yeux.
  Future<void> _marquerCommeLu() async {
    // Seulement ce que l'utilisateur a sous les yeux : quittée conversation
    // ouverte, l'écran restait monté, et chaque message reçu partait « lu »
    // alors que personne ne l'avait vu. Le retour à l'écran rattrape.
    // De même quand on relit plus haut : les nouveaux sont retenus sous le
    // bouton « dernier message », leur auteur ne doit pas lire « Lu ».
    if (!auPremierPlan || _connus != null) return;
    final timeline = _timeline;
    final room = ref.read(roomProvider(widget.conversationId));
    if (timeline == null || room == null) return;

    // La timeline va du plus récent au plus ancien. Un message en cours
    // d'envoi porte un identifiant local, que le serveur ne connaît pas.
    matrix.Event? dernier;
    for (final event in timeline.events) {
      if (event.eventId.startsWith(r'$') &&
          (event.status == matrix.EventStatus.synced ||
              event.status == matrix.EventStatus.sent)) {
        dernier = event;
        break;
      }
    }
    if (dernier == null || dernier.eventId == _dernierLu) return;

    _dernierLu = dernier.eventId;
    // Retenu tout de suite, sans attendre le serveur : `notificationCount` ne
    // retombe qu'au sync suivant, et la liste affichait donc encore en gras
    // la conversation qu'on vient de lire.
    final id = dernier.eventId;
    ref
        .read(derniersLusProvider.notifier)
        .update((etat) => {...etat, widget.conversationId: id});
    // La liste vit hors du graphe Riverpod : sans ce coup de semonce, elle ne
    // se reconstruirait qu'au prochain événement.
    ref.read(matrixStateNotifierProvider.notifier).state++;
    try {
      await room.setReadMarker(dernier.eventId, mRead: dernier.eventId);
    } catch (e) {
      // Rejouable au prochain passage plutôt que perdu pour la session.
      _dernierLu = null;
      debugPrint('ChatScreen: marquage lu impossible : $e');
    }
  }

  Future<void> _initTimeline() async {
    final room = ref.read(roomProvider(widget.conversationId));
    debugPrint('ChatScreen: initTimeline for room ${widget.conversationId}');
    debugPrint('ChatScreen: room found = ${room != null}');

    if (room == null) {
      debugPrint('ChatScreen: room is null, cannot load timeline');
      return;
    }

    // Vérifier que l'utilisateur est bien membre de la room
    final membership = room.membership;
    debugPrint('ChatScreen: membership = $membership');
    if (membership != matrix.Membership.join) {
      debugPrint('ChatScreen: user is not a member of this room');
      if (mounted) {
        // Retourner à home si l'utilisateur n'est plus membre
        context.go('/home');
      }
      return;
    }

    try {
      final timeline = await room.getTimeline(
        onUpdate: () {
          if (!mounted) return;
          setState(() {});
          // Un message reçu pendant qu'on lit l'écran doit être marqué lu lui
          // aussi : sans cela il reste compté comme non lu dès qu'on sort.
          unawaited(_marquerCommeLu());
        },
      );
      stabiliserFil(timeline);

      debugPrint(
        'ChatScreen: timeline loaded, events count = ${timeline.events.length}',
      );

      // Complète la liste des membres : elle alimente les propositions après un
      // « @ », et un bot fraîchement invité n'y figure pas encore.
      unawaited(
        room.requestParticipants().catchError((Object e) {
          debugPrint('ChatScreen: membres non rafraîchis ($e)');
          return <matrix.User>[];
        }),
      );

      // Charger l'historique si la timeline est vide ou a peu de messages
      if (_aReparer) {
        // Demander de l'historique pendant la réparation la ferait
        // recommencer : il le sera après, au besoin.
        unawaited(_reparation!.reparer(dAbord: room.id));
      } else if (timeline.events.length < 20) {
        debugPrint('ChatScreen: requesting more history...');
        try {
          await timeline.requestHistory(historyCount: 50);
          debugPrint(
            'ChatScreen: after history request, events count = ${timeline.events.length}',
          );
        } catch (e) {
          debugPrint('ChatScreen: error requesting history: $e');
          // Ignorer l'erreur de chargement d'historique
        }
      }

      if (mounted) {
        setState(() {
          _timeline = timeline;
        });
        unawaited(_marquerCommeLu());
        unawaited(_restaurerCitation());
      }
    } catch (e) {
      debugPrint('ChatScreen: error loading timeline: $e');
      if (mounted) {
        context.go('/home');
      }
    }
  }

  Future<void> _sendMessage(String content) async {
    final room = ref.read(roomProvider(widget.conversationId));
    if (room == null) return;

    // Le message part : son brouillon n'a plus lieu d'être. Avant l'envoi et
    // non après : hors réseau, `sendTextEvent` peut durer, et ce qu'on retape
    // pendant ce temps est un nouveau brouillon qu'un effacement d'après coup
    // emporterait.
    Brouillons.instance.effacer(widget.conversationId);

    // parseCommands: false -> un message « /commande » (ex. vers un bot) est
    // envoyé tel quel, sans être intercepté comme commande client Matrix.
    //
    // Sans attendre son départ : la bulle paraît tout de suite, et hors
    // ligne le message attend le réseau jusqu'à une semaine (`delaiEnvoi`).
    // Attendu, il gardait la citation affichée au-dessus de la saisie.
    final citation = _replyTo;
    setState(() => _replyTo = null);
    final etat = ref.read(matrixStateNotifierProvider.notifier);
    final txid = room.client.generateUniqueTransactionId();
    final bandeaux = ScaffoldMessenger.of(context);
    final alerte = Timer(
      _delaiEcriture,
      () => _signalerEnvoiFige(room, txid, content, bandeaux),
    );
    unawaited(
      room
          .sendTextEvent(
            content,
            txid: txid,
            inReplyTo: citation,
            parseCommands: false,
          )
          .then<void>(
            // La liste des conversations lit le client hors graphe Riverpod.
            (_) {
              etat.state++;
            },
            onError: (Object e, StackTrace pile) {
              // Le type seul : le texte d'une erreur de base porte le message.
              final rapport = 'Message non envoyé : ${e.runtimeType}';
              debugPrint('$rapport\n$pile');
              unawaited(
                Sentry.captureMessage(rapport, level: SentryLevel.error),
              );
              return _rendreLeMessage(room, txid, content, citation, bandeaux);
            },
          )
          .whenComplete(alerte.cancel),
    );

    unawaited(_revenirEnBas());
  }

  /// Au-delà, l'écho d'un message toujours pas écrit n'est plus une lenteur.
  static const _delaiEcriture = Duration(seconds: 20);

  /// Une écriture locale qui se fige ne lève rien, et l'horloge tourne sans
  /// fin. Une coupure réseau ne passe pas par là : l'écho s'écrit avant.
  void _signalerEnvoiFige(
    matrix.Room room,
    String txid,
    String texte,
    ScaffoldMessengerState bandeaux,
  ) {
    if ((room.client as ClientRempart).ecrits.contains(txid)) return;
    unawaited(
      Sentry.captureMessage(
        'Envoi bloqué : écriture locale',
        level: SentryLevel.warning,
      ),
    );
    // Rien n'est renvoyé ni abandonné : l'écriture peut reprendre, et le
    // message partir.
    bandeaux.showSnackBar(
      SnackBar(
        content: const Text(
          'Envoi bloqué sur cet appareil, ce message peut encore partir.',
        ),
        showCloseIcon: true,
        action: SnackBarAction(
          label: 'Copier',
          onPressed: () =>
              unawaited(Clipboard.setData(ClipboardData(text: texte))),
        ),
      ),
    );
  }

  /// L'envoi a levé (écriture locale en échec, refus définitif du serveur) :
  /// le dire, et remettre le texte dans la barre.
  Future<void> _rendreLeMessage(
    matrix.Room room,
    String txid,
    String texte,
    matrix.Event? citation,
    ScaffoldMessengerState bandeaux,
  ) async {
    final client = room.client as ClientRempart;
    // Parti quand même, seule l'écriture d'après a échoué : le rendre ferait
    // un doublon.
    if (client.partis.contains(txid)) return;
    bandeaux.showSnackBar(
      const SnackBar(content: Text('Message non envoyé')),
    );
    final libre = mounted
        ? _saisie.text.isEmpty && _replyTo == null
        : Brouillons.instance.pour(room.id) == null;
    if (!libre) {
      // Un autre message est commencé : celui-ci reste dans sa bulle, qui
      // propose alors « Réessayer ». Le SDK n'a pas pu l'écrire lui-même.
      // ignore: invalid_use_of_internal_member
      _timeline?.events.where((m) => m.eventId == txid).firstOrNull?.status =
          matrix.EventStatus.error;
      if (mounted) setState(() {});
      return;
    }
    if (mounted) {
      setState(() => _replyTo = citation);
      _saisie.value = TextEditingValue(
        text: texte,
        selection: TextSelection.collapsed(offset: texte.length),
      );
    } else {
      Brouillons.instance.definir(
        room.id,
        Brouillon(texte: texte, reponseA: citation?.eventId),
      );
    }
    await client.abandonner(room, txid);
  }

  /// Libère les messages retenus et va au plus récent (liste inversée : c'est
  /// l'index 0).
  Future<void> _revenirEnBas() async {
    if (!mounted) return;
    setState(() => _connus = null);
    unawaited(_marquerCommeLu());
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_itemScrollController.isAttached) return;
    if (animationsReduites(context)) {
      _itemScrollController.jumpTo(index: 0);
    } else {
      await _itemScrollController.scrollTo(
        index: 0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  /// Quitter le bas du fil retient les messages à venir des autres ; y revenir
  /// à la main les libère sans bouger ce qu'on lit : ils sont juste dessous.
  void _retenirOuLiberer(Iterable<ItemPosition> positions) {
    // 2 % de marge : un doigt posé ne suffit pas à quitter le bas.
    final enBas = positions.isEmpty ||
        positions.any((p) => p.index == 0 && p.itemLeadingEdge > -0.02);
    if (!enBas) {
      if (_connus == null) {
        setState(() => _connus = {for (final e in _messages()) cleMedia(e)});
      }
      return;
    }
    final connus = _connus;
    if (connus == null) return;
    // Le message du bas, à retrouver une fois les retenus rendus au fil. Son
    // rang se compte en bulles : un album n'en fait qu'une.
    final tous = _messages();
    final rang = _retenus == 0
        ? 0
        : grouperParAlbum(tous).indexWhere(
            (groupe) => groupe.any((e) => connus.contains(cleMedia(e))),
          );
    setState(() => _connus = null);
    unawaited(_marquerCommeLu());
    if (rang <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _itemScrollController.isAttached) {
        _itemScrollController.jumpTo(index: rang);
      }
    });
  }

  /// Le fil, et par-dessus le bouton qui ramène au dernier message quand on
  /// s'en est éloigné, avec le nombre de ceux arrivés depuis.
  Widget _avecRetourEnBas(Widget fil) {
    final visible = !_isSearching && _connus != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        fil,
        if (visible)
          Positioned(
            right: RempartTokens.espaceM,
            bottom: RempartTokens.espaceS,
            child: Badge(
              isLabelVisible: _retenus > 0,
              label: Text('$_retenus'),
              child: FloatingActionButton.small(
                heroTag: null,
                tooltip: 'Aller au dernier message',
                onPressed: () => unawaited(_revenirEnBas()),
                child: const Icon(Icons.keyboard_arrow_down),
              ),
            ),
          ),
      ],
    );
  }

  /// Propose une source de pièce jointe, puis envoie le fichier retenu.
  Future<void> _choisirPieceJointe() async {
    if (_envoiPieceJointe) return;

    final source = estIOS
        ? await _demanderSourceCupertino()
        : await _demanderSourceMaterial();
    if (source == null || !mounted) return;

    try {
      final fichiers = await _selectionner(source);
      if (fichiers.isEmpty || !mounted) return;
      await _proposerEnvoi(fichiers);
    } catch (e) {
      _signaler('Impossible de joindre le fichier : $e');
    }
  }

  /// Ce qu'une autre application a partagé : même aperçu, même envoi qu'une
  /// pièce jointe choisie ici. Le texte qui accompagne des fichiers en devient
  /// la légende ; seul, il attend dans la barre de saisie.
  Future<void> _accueillirPartage(Partage partage) async {
    if (partage.fichiers.isEmpty) return;
    try {
      final fichiers = await partage.versMatrixFiles();
      if (!mounted) return;
      await _proposerEnvoi(fichiers, legende: partage.texte);
    } catch (e) {
      _signaler('Impossible de joindre le fichier : $e');
    }
  }

  /// Collé ou déposé, seulement quand la conversation est devant soi : ni
  /// écran ni feuille par-dessus (dont l'aperçu d'envoi lui-même), ni
  /// recherche, ni salon en lecture seule, ni envoi en cours.
  bool get _accepteFichiersEntrants =>
      mounted &&
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      !_isSearching &&
      !_envoiPieceJointe &&
      _peutEcrire;

  /// Fichiers collés (Ctrl+V) ou déposés dans le navigateur : même aperçu,
  /// même envoi qu'une pièce jointe choisie ici.
  Future<void> _accueillirFichiersEntrants(
    Future<List<FichierEntrant>> lecture,
  ) async {
    if (!_accepteFichiersEntrants) return;
    try {
      final fichiers = await lecture;
      if (fichiers.isEmpty || !mounted) return;
      await _proposerEnvoi([
        for (final fichier in fichiers)
          matrix.MatrixFile.fromMimeType(
            bytes: fichier.octets,
            name: fichier.nom,
            mimeType: fichier.mime,
          ),
      ]);
    } catch (e) {
      _signaler('Impossible de joindre le fichier : $e');
    }
  }

  void _surSurvolDepot({required bool actif}) {
    _finSurvol?.cancel();
    if (actif && _accepteFichiersEntrants) {
      // Le navigateur répète le survol tant qu'il dure : son silence vaut fin,
      // une sortie de fenêtre n'étant pas toujours signalée.
      _finSurvol = Timer(
        const Duration(milliseconds: 600),
        () => _surSurvolDepot(actif: false),
      );
      if (!_survolDepot) setState(() => _survolDepot = true);
    } else if (_survolDepot && mounted) {
      setState(() => _survolDepot = false);
    }
  }

  /// Aperçu, légende et qualité, puis envoi.
  Future<void> _proposerEnvoi(
    List<matrix.MatrixFile> fichiers, {
    String? legende,
  }) async {
    // Légende AVANT l'envoi : joindre une image sans pouvoir dire ce qu'on en
    // attend obligeait à écrire un second message, que le destinataire
    // rattachait de tête. C'est aussi là que se décide la qualité.
    final limite = await ref.read(matrixServiceProvider).limiteEnvoi();
    if (!mounted) return;
    // Le texte déjà tapé devient la légende : l'image partait sans lui, et il
    // restait dans la barre, à envoyer à part. Il ne quitte la barre qu'à
    // l'envoi, renoncer le laisse en place.
    final tape = _saisie.text.trim();
    final choix = await _demanderLegende(
      fichiers,
      limite,
      legende: legende ?? tape,
    );
    if (choix == null || !mounted) return;
    if (legende == null) _saisie.clear();
    final parti = await _envoyerPiecesJointes(fichiers, choix, limite: limite);
    // Rien n'est parti : la légende revient dans la barre, sinon le texte
    // tapé était perdu avec l'envoi.
    if (!parti && mounted && _saisie.text.isEmpty) _saisie.text = choix.legende;
  }

  Future<_SourcePieceJointe?> _demanderSourceMaterial() {
    return feuilleAdaptative<_SourcePieceJointe>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Photos et vidéos'),
              subtitle: const Text('Plusieurs à la fois'),
              onTap: () => Navigator.pop(context, _SourcePieceJointe.galerie),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Prendre une photo'),
              onTap: () => Navigator.pop(context, _SourcePieceJointe.camera),
            ),
            ListTile(
              leading: const Icon(Icons.videocam_outlined),
              title: const Text('Filmer une vidéo'),
              onTap: () => Navigator.pop(context, _SourcePieceJointe.video),
            ),
            ListTile(
              leading: const Icon(Icons.attach_file),
              title: const Text('Fichier'),
              onTap: () => Navigator.pop(context, _SourcePieceJointe.fichier),
            ),
          ],
        ),
      ),
    );
  }

  Future<_SourcePieceJointe?> _demanderSourceCupertino() {
    return showCupertinoModalPopup<_SourcePieceJointe>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context, _SourcePieceJointe.galerie),
            child: const Text('Photos et vidéos'),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context, _SourcePieceJointe.camera),
            child: const Text('Prendre une photo'),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context, _SourcePieceJointe.video),
            child: const Text('Filmer une vidéo'),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context, _SourcePieceJointe.fichier),
            child: const Text('Fichier'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
      ),
    );
  }

  /// Ouvre le sélecteur correspondant et renvoie le fichier prêt à envoyer.
  ///
  /// `MatrixFile.fromMimeType` choisit seul le bon type d'événement Matrix
  /// (image, vidéo, audio ou fichier) d'après le contenu.
  /// Médias choisis, dans leur qualité d'origine.
  ///
  /// Rien n'est réduit ici : la compression a lieu à l'envoi, et seulement si
  /// l'utilisateur n'a pas demandé « HD ». Comprimer dès la sélection
  /// interdirait ce choix, l'original étant alors déjà perdu.
  Future<List<matrix.MatrixFile>> _selectionner(
    _SourcePieceJointe source,
  ) async {
    final picker = ImagePicker();
    switch (source) {
      case _SourcePieceJointe.galerie:
        // Plusieurs d'un coup : partager quinze photos de vacances une par
        // une n'a aucun sens.
        final choisis = await picker.pickMultipleMedia();
        return _versMatrixFiles(choisis);

      case _SourcePieceJointe.camera:
        final choisi = await picker.pickImage(source: ImageSource.camera);
        return _versMatrixFiles([?choisi]);

      case _SourcePieceJointe.video:
        final choisi = await picker.pickVideo(source: ImageSource.camera);
        return _versMatrixFiles([?choisi]);

      case _SourcePieceJointe.fichier:
        final choisis = await FilePicker.pickFiles();
        return [
          for (final fichier in choisis)
            // Un document reste sur le disque jusqu'à l'envoi, qui le lit en
            // flux (`fichierAEnvoyer`). Le web n'a pas de chemin : il garde
            // les octets.
            if (fichier.path case final chemin? when !estWeb)
              await fichierAEnvoyer(chemin, nom: fichier.name)
            else
              matrix.MatrixFile.fromMimeType(
                bytes: await fichier.readAsBytes(),
                name: fichier.name,
              ),
        ];
    }
  }

  Future<List<matrix.MatrixFile>> _versMatrixFiles(List<XFile> choisis) async {
    return [
      for (final choisi in choisis)
        matrix.MatrixFile.fromMimeType(
          bytes: await choisi.readAsBytes(),
          name: choisi.name,
          mimeType: choisi.mimeType,
        ),
    ];
  }

  /// Aperçu de la pièce jointe et saisie d'une légende.
  ///
  /// Renvoie la légende (éventuellement vide) ou null si l'utilisateur renonce.
  Future<ChoixEnvoi?> _demanderLegende(
    List<matrix.MatrixFile> fichiers,
    int? limiteEnvoi, {
    String? legende,
  }) {
    return feuilleAdaptative<ChoixEnvoi>(
      context: context,
      isScrollControlled: true,
      builder: (context) => FeuilleLegende(
        fichiers: fichiers,
        limiteEnvoi: limiteEnvoi,
        legende: legende,
      ),
    );
  }

  /// Envoie le vocal qui vient d'être enregistré.
  ///
  /// Même chemin qu'une pièce jointe : le SDK chiffre le média quand la room
  /// l'est. L'échec est dit, car l'enregistrement est alors perdu et il faut
  /// le refaire.
  Future<void> _envoyerVocal(VocalEnregistre vocal) async {
    // Jamais jeté : l'enregistrement n'existe qu'ici. Le bandeau reste à
    // l'envoi déjà en cours, s'il y en a un.
    final seul = !_envoiPieceJointe;
    if (seul) setState(() => _envoiPieceJointe = true);
    try {
      await ref
          .read(matrixServiceProvider)
          .envoyerVocal(
            roomId: widget.conversationId,
            octets: vocal.octets,
            secondes: vocal.secondes,
            formeOnde: vocal.formeOnde,
            mimeType: vocal.mimeType,
            nom: vocal.nom,
          );
      ref.read(matrixStateNotifierProvider.notifier).state++;
    } catch (e) {
      _signaler('Message vocal non envoyé : $e');
    } finally {
      if (seul && mounted) setState(() => _envoiPieceJointe = false);
    }
  }

  /// Envoie les médias choisis.
  ///
  /// Un seul part comme avant (`sendFile`, dont la bulle paraît dès le début
  /// du téléversement). Plusieurs partent d'un bloc (`envoyerAlbum`) :
  /// téléversés d'abord, annoncés ensuite, pour que le contact les reçoive
  /// ensemble et non une à une au rythme des téléversements. Le bandeau dit
  /// où en est la préparation, la seule attente qui reste.
  ///
  /// La légende n'accompagne que le PREMIER : répétée sur chacun, elle
  /// donnerait quinze fois le même texte dans le fil.
  /// Faux quand aucun média n'est arrivé jusqu'au fil.
  Future<bool> _envoyerPiecesJointes(
    List<matrix.MatrixFile> fichiers,
    ChoixEnvoi choix, {
    int? limite,
  }) async {
    final total = fichiers.length;
    var parti = true;
    setState(() {
      _envoiPieceJointe = true;
      _etapeEnvoi = total > 1 ? "Préparation de l'envoi · 0 sur $total" : null;
    });
    final service = ref.read(matrixServiceProvider);
    void suivre(int envoyes, int taille) {
      if (!mounted || taille == 0) return;
      setState(() {
        _progressionEnvoi = envoyes / taille;
        if (total == 1) {
          _etapeEnvoi =
              'Envoi · ${100 * envoyes ~/ taille} % · '
              '${CompressionImage.poidsLisible(envoyes)} sur '
              '${CompressionImage.poidsLisible(taille)}';
        }
      });
    }

    try {
      final aEnvoyer = [
        for (final fichier in fichiers)
          if (choix.hauteQualite) fichier else await _allege(fichier, limite),
      ];
      if (total == 1) {
        await service.sendFile(
          roomId: widget.conversationId,
          file: aEnvoyer.single,
          caption: choix.legende,
          progression: suivre,
        );
      } else {
        await service.envoyerAlbum(
          roomId: widget.conversationId,
          fichiers: aEnvoyer,
          legende: choix.legende,
          progression: suivre,
          auFil: (prets) {
            if (!mounted) return;
            setState(() {
              _etapeEnvoi = prets < total
                  ? "Préparation de l'envoi · $prets sur $total"
                  : 'Envoi des $total pièces jointes...';
            });
          },
        );
      }
    } on EnvoiInterrompu catch (e) {
      parti = e.envoyes > 0;
      _signalerEchecEnvoi(e.envoyes, e.cause);
    } catch (e) {
      parti = false;
      _signalerEchecEnvoi(0, e);
    } finally {
      // Quittée pendant l'envoi, la conversation n'a plus de `ref` : le SDK
      // finit l'envoi sans elle.
      if (mounted) {
        // La liste des conversations lit le client Matrix hors graphe
        // Riverpod.
        ref.read(matrixStateNotifierProvider.notifier).state++;
        setState(() {
          _envoiPieceJointe = false;
          _etapeEnvoi = null;
          _progressionEnvoi = null;
        });
      }
    }
    return parti;
  }

  /// On dit combien sont partis : sur un lot, « échec » seul laisserait
  /// croire que rien n'est parti.
  void _signalerEchecEnvoi(int envoyes, Object? cause) {
    if (cause is matrix.FileTooBigMatrixException) {
      // Le message du SDK est en anglais et parle d'octets : on dit la même
      // chose dans la langue de l'application.
      final max = CompressionImage.poidsLisible(cause.maxFileSize);
      final taille = CompressionImage.poidsLisible(cause.actualFileSize);
      _signaler(
        envoyes == 0
            ? 'Trop volumineux : $taille, le serveur accepte $max au plus.'
            : '$envoyes envoyé(s). Le suivant fait $taille, '
                  'le serveur accepte $max au plus.',
      );
      return;
    }
    final raison = cause ?? 'message refusé, à renvoyer depuis la conversation';
    _signaler(
      envoyes == 0
          ? 'Envoi impossible : $raison'
          : '$envoyes envoyé(s), puis erreur : $raison',
    );
  }

  /// Version allégée d'une photo ou d'une vidéo, ou le fichier tel quel si
  /// ça n'a pas de sens.
  Future<matrix.MatrixFile> _allege(
    matrix.MatrixFile fichier,
    int? limite,
  ) async {
    if (fichier is FichierSurDisque) return fichier;
    if (fichier.mimeType.startsWith('video/')) {
      return _allegeVideo(fichier, limite);
    }
    final octets = await CompressionImage.alleger(
      fichier.bytes,
      fichier.mimeType,
    );
    if (identical(octets, fichier.bytes)) return fichier;
    return matrix.MatrixFile.fromMimeType(
      bytes: octets,
      name: fichier.name,
      mimeType: fichier.mimeType,
    );
  }

  /// Une vidéo en 720p (`CompressionVideo`), le bandeau disant où en est la
  /// compression : c'est elle, et non le téléversement, qui prend le temps.
  Future<matrix.MatrixFile> _allegeVideo(
    matrix.MatrixFile video,
    int? limite,
  ) async {
    final avant = _etapeEnvoi;
    void etape(String texte) {
      if (mounted) setState(() => _etapeEnvoi = texte);
    }

    etape('Compression de la vidéo...');
    try {
      final octets = await CompressionVideo.alleger(
        video.bytes,
        limite: limite,
        progression: (pourcent) =>
            etape('Compression de la vidéo · $pourcent %'),
      );
      if (octets == null) return video;
      // Toujours un MP4 en sortie, quel que soit le format filmé.
      final nom = video.name.contains('.')
          ? '${video.name.substring(0, video.name.lastIndexOf('.'))}.mp4'
          : '${video.name}.mp4';
      return matrix.MatrixFile.fromMimeType(
        bytes: octets,
        name: nom,
        mimeType: 'video/mp4',
      );
    } finally {
      if (mounted) setState(() => _etapeEnvoi = avant);
    }
  }

  /// Nom de fichier proposé par l'expéditeur, ramené à quelque chose de sûr.
  ///
  /// Il vient d'un tiers : le reprendre tel quel permettrait d'écrire ailleurs
  /// que dans le dossier voulu.
  String _nomSur(matrix.Event event) {
    final brut = event.content.tryGet<String>('filename') ??
        event.content.tryGet<String>('body');
    final base = (brut ?? '').split(RegExp(r'[/\\]')).last.trim();
    final garde = base.replaceAll(RegExp('[^A-Za-z0-9._ -]'), '').trim();
    if (garde.isEmpty || garde.replaceAll('.', '').isEmpty) {
      return 'piece-jointe-${event.eventId.hashCode.abs()}';
    }
    return garde.length > 80 ? garde.substring(garde.length - 80) : garde;
  }

  /// Récupère et déchiffre la pièce jointe, puis l'écrit dans un fichier
  /// temporaire. Renvoie null en cas d'échec (le message est déjà affiché).
  Future<File?> _fichierTemporaire(matrix.Event event) async {
    try {
      final dossier = Directory('${(await getTemporaryDirectory()).path}/pieces');
      await dossier.create(recursive: true);
      final fichier = File('${dossier.path}/${_nomSur(event)}');
      await _telechargerAvecSuivi(event, fichier);
      return fichier;
    } catch (e) {
      _signaler('Téléchargement impossible : $e');
      return null;
    }
  }

  /// Enregistre la pièce jointe : dans la galerie pour une image ou une vidéo,
  /// où l'on veut pour tout autre fichier (voir [_enregistrerSous]).
  Future<void> _enregistrerPieceJointe(matrix.Event event) async {
    if (estWeb) {
      await _telechargerDansLeNavigateur(event);
      return;
    }
    if (!event.isImageMessage && !event.isVideoMessage) {
      await _enregistrerSous(event);
      return;
    }
    final fichier = await _fichierTemporaire(event);
    if (fichier == null || !mounted) return;

    try {
      if (event.isVideoMessage) {
        await Gal.putVideo(fichier.path, album: 'Rempart');
      } else {
        await Gal.putImage(fichier.path, album: 'Rempart');
      }
      _signaler('Enregistré dans la galerie (album Rempart).');
    } on GalException catch (e) {
      // Autorisation refusée le plus souvent : la feuille de partage reste une
      // porte de sortie plutôt qu'un échec sec.
      _signaler('Galerie indisponible (${e.type.name}), partage proposé.');
      if (mounted) await _partagerFichier(fichier, event);
    }
  }

  /// Un fichier (PDF, document...) s'enregistre par la fenêtre « Enregistrer
  /// sous » du système, qui laisse choisir le dossier. La galerie n'accepte que
  /// les médias, et la feuille de partage, utilisée jusqu'au 2026-10-22, ne
  /// proposait pas d'enregistrer sur le téléphone : une facture reçue d'un
  /// agent ne pouvait aller que dans une autre application.
  Future<void> _enregistrerSous(matrix.Event event) async {
    if (estAndroid) return _enregistrerSousAndroid(event);
    // ponytail: iOS passe encore par les octets en mémoire
    // (`FilePicker.saveFile`) ; un pont natif comme sur Android le jour où
    // l'on y reçoit de gros fichiers.
    try {
      final fichier = await event.downloadAndDecryptAttachment();
      final chemin = await FilePicker.saveFile(
        dialogTitle: 'Enregistrer',
        fileName: _nomSur(event),
        bytes: fichier.bytes,
        mimeType: fichier.mimeType,
      );
      if (chemin != null) _signaler('Fichier enregistré.');
    } catch (e) {
      _signaler('Enregistrement impossible : $e');
    }
  }

  /// Android : le fichier est téléchargé et déchiffré en flux dans le
  /// dossier de l'application, copié par le système là où l'utilisateur le
  /// veut, puis effacé. Une fois enregistré, « Ouvrir » le confie à
  /// l'application qu'Android propose (l'installateur pour un APK, si
  /// Rempart a le droit d'installer des applications).
  ///
  /// Le dossier des fichiers et non le cache, que le système vide quand la
  /// place manque, fichier ouvert compris (piège des vidéos).
  Future<void> _enregistrerSousAndroid(matrix.Event event) async {
    final dossier = Directory(
      '${(await getApplicationSupportDirectory()).path}/enregistrement',
    );
    try {
      if (await dossier.exists()) await dossier.delete(recursive: true);
      await dossier.create(recursive: true);
      final nom = _nomSur(event);
      final fichier = File('${dossier.path}/$nom');
      await _telechargerAvecSuivi(event, fichier);
      final mime = event.attachmentMimetype;
      final adresse = await FichiersAndroid.enregistrerSous(
        fichier.path,
        nom: nom,
        mime: mime,
      );
      if (adresse == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Fichier enregistré.'),
          action: SnackBarAction(
            label: 'Ouvrir',
            onPressed: () async {
              if (!await FichiersAndroid.ouvrir(adresse, mime)) {
                _signaler('Aucune application ne sait ouvrir ce fichier.');
              }
            },
          ),
        ),
      );
    } catch (e) {
      _signaler('Enregistrement impossible : $e');
    } finally {
      if (await dossier.exists()) await dossier.delete(recursive: true);
    }
  }

  /// Télécharge la pièce jointe dans [destination], déchiffrée en flux. Au
  /// delà de 5 Mo, un bandeau dit où en est le téléchargement : un APK de
  /// 100 Mo prend une minute sur un réseau mobile. Le bandeau passe par le
  /// messager de l'application, il reste donc visible par-dessus l'aperçu.
  Future<void> _telechargerAvecSuivi(
    matrix.Event event,
    File destination,
  ) async {
    final total = event.infoMap.tryGet<int>('size') ?? 0;
    if (total < 5 << 20) return telechargerPieceJointe(event, destination);
    final recus = ValueNotifier<int>(0);
    final bandeau = ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(hours: 1),
        content: ValueListenableBuilder<int>(
          valueListenable: recus,
          builder: (context, n, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Téléchargement · ${100 * n ~/ total} % · '
                '${CompressionImage.poidsLisible(n)} sur '
                '${CompressionImage.poidsLisible(total)}',
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: n / total),
            ],
          ),
        ),
      ),
    );
    try {
      await telechargerPieceJointe(
        event,
        destination,
        progression: (n, _) => recus.value = n,
      );
    } finally {
      bandeau.close();
    }
  }

  /// Sur le web, ni galerie ni dossier temporaire : le navigateur télécharge.
  Future<bool> _telechargerDansLeNavigateur(matrix.Event event) async {
    try {
      final fichier = await event.downloadAndDecryptAttachment();
      await telechargerDansLeNavigateur(
        fichier.bytes,
        nom: _nomSur(event),
        mime: fichier.mimeType,
      );
      return true;
    } catch (e) {
      _signaler('Téléchargement impossible : $e');
      return false;
    }
  }

  /// Enregistre toutes les photos d'un album, l'une après l'autre.
  ///
  /// Une à une, comme l'envoi : quinze photos déchiffrées ensemble pèsent en
  /// mémoire, et un échec au milieu doit dire combien sont déjà passées.
  Future<void> _enregistrerLot(List<matrix.Event> images) async {
    var faites = 0;
    for (final image in images) {
      if (!mounted) return;
      final ok = estWeb
          ? await _telechargerDansLeNavigateur(image)
          : await _versLaGalerie(image);
      if (!ok) break;
      faites++;
    }
    if (faites == 0) return;
    final ou = estWeb ? 'téléchargée' : 'enregistrée';
    final total = images.length;
    _signaler(
      faites == total
          ? '$faites photo${faites > 1 ? 's' : ''} $ou${faites > 1 ? 's' : ''}'
                '${estWeb ? '' : ' (album Rempart)'}.'
          : '$faites sur $total ${ou}s, puis erreur.',
    );
  }

  /// Une photo dans la galerie, sans repli sur le partage : dans un lot, une
  /// feuille de partage par photo serait pire qu'un arrêt franc.
  Future<bool> _versLaGalerie(matrix.Event image) async {
    final fichier = await _fichierTemporaire(image);
    if (fichier == null) return false;
    try {
      await Gal.putImage(fichier.path, album: 'Rempart');
      return true;
    } on GalException catch (e) {
      _signaler('Galerie indisponible (${e.type.name}).');
      return false;
    }
  }

  /// Ouvre une image en plein écran, et avec elle le reste de son [album],
  /// qui se parcourt d'un glissement.
  ///
  /// La visionneuse charge elle-même ses images, depuis la mémoire quand la
  /// vignette les y a déjà mises : elle s'ouvre sans attendre.
  Future<void> _ouvrirImage(
    matrix.Event event, {
    List<matrix.Event>? album,
  }) async {
    // Le fil va du plus récent au plus ancien ; la visionneuse suit l'envoi.
    // Les vidéos d'un album ont leur propre lecteur.
    final images = (album ?? [event]).reversed
        .where((media) => media.isImageMessage)
        .toList();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => VisionneuseImage(
          images: images,
          depart: math.max(0, images.indexOf(event)),
          onEnregistrer: _enregistrerPieceJointe,
          onEnregistrerTout: _enregistrerLot,
          onPartager: _partagerPieceJointe,
        ),
      ),
    );
  }

  /// Un fichier s'ouvre en aperçu d'un appui, comme une photo.
  Future<void> _ouvrirFichier(matrix.Event fichier) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => ApercuFichier(
          event: fichier,
          onEnregistrer: _enregistrerPieceJointe,
          onPartager: _partagerPieceJointe,
        ),
      ),
    );
  }

  /// Lit une vidéo en plein écran, sans avoir à l'enregistrer d'abord.
  Future<void> _ouvrirVideo(matrix.Event video) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => LecteurVideo(
          video: video,
          onEnregistrer: _enregistrerPieceJointe,
          onPartager: _partagerPieceJointe,
        ),
      ),
    );
  }

  Future<void> _partagerPieceJointe(matrix.Event event) async {
    // Un navigateur d'ordinateur ne partage pas de fichier : la pièce jointe
    // se télécharge, et se partage ensuite d'où l'on veut.
    if (estWeb) {
      await _telechargerDansLeNavigateur(event);
      return;
    }
    final fichier = await _fichierTemporaire(event);
    if (fichier == null || !mounted) return;
    await _partagerFichier(fichier, event);
  }

  Future<void> _partagerFichier(File fichier, matrix.Event event) async {
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(fichier.path)],
          text: event.legendePieceJointe,
        ),
      );
    } catch (e) {
      _signaler('Partage impossible : $e');
    }
  }

  void _signaler(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  /// Copie le texte du message dans le presse-papiers.
  ///
  /// On copie `plaintextBody` (corps déchiffré) et non `body` : sur un message
  /// chiffré, ce dernier ne contient pas le texte lisible.
  Future<void> _copierMessage(matrix.Event event) async {
    final texte = _texteAffiche(event);
    if (texte.isEmpty) return;

    await Clipboard.setData(ClipboardData(text: texte));
    if (!mounted) return;

    // Android 13+ affiche déjà sa propre confirmation système de copie.
    if (estIOS) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Message copié'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  /// Faux dans un salon en lecture seule (canal officiel) : ni saisie, ni
  /// réponse, ni réaction.
  bool get _peutEcrire =>
      ref.read(roomProvider(widget.conversationId))?.peutEcrire ?? false;

  void _setReplyTo(matrix.Event event) {
    setState(() => _replyTo = event);
    // La citation fait partie du brouillon : sans cela, revenir dans la
    // conversation rendait le texte sans ce à quoi il répondait.
    _surSaisie();
    // Répondre, c'est écrire : le champ prend le focus et le clavier s'ouvre,
    // comme sur WhatsApp. Sans cela, la citation s'affichait et il fallait
    // encore viser le champ (REMPART-37). L'appel suit le `pop` de la feuille
    // d'options : le nœud devient l'enfant focalisé de la portée de l'écran,
    // et reçoit le focus quand la feuille a fini de se retirer.
    _focusSaisie.requestFocus();
  }

  void _cancelReply() {
    setState(() => _replyTo = null);
    _surSaisie();
  }

  void _showMessageOptions(matrix.Event event) {
    final currentUserId = ref.read(currentMatrixUserIdProvider);
    final isMine = event.senderId == currentUserId;

    if (estIOS) {
      _showCupertinoMessageOptions(event, isMine);
    } else {
      _showMaterialMessageOptions(event, isMine);
    }
  }

  void _showCupertinoMessageOptions(matrix.Event event, bool isMine) {
    showCupertinoModalPopup(
      context: context,
      builder: (context) => CupertinoActionSheet(
        // Même rangée que sur Android : une validation demandée par un agent
        // doit se donner d'un appui, quelle que soit la plateforme.
        message: event.redacted || !_peutEcrire
            ? null
            : _rangeeReactions(event),
        actions: [
          if (_peutEcrire)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(context);
                _setReplyTo(event);
              },
              child: const Text('Répondre'),
            ),
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.pop(context);
              _copierMessage(event);
            },
            child: const Text('Copier'),
          ),
          if (_texteAffiche(event).trim().isNotEmpty)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(context);
                ouvrirSelectionTexte(context, _texteAffiche(event));
              },
              child: const Text('Sélectionner le texte'),
            ),
          if (_lisibleAVoixHaute(event))
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(context);
                _basculerLecture(event);
              },
              child: Text(
                _enLecture(event) ? 'Arrêter la lecture' : 'Lire à voix haute',
              ),
            ),
          if (event.porteUnFichier) ...[
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(context);
                _enregistrerPieceJointe(event);
              },
              child: const Text('Enregistrer'),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(context);
                _partagerPieceJointe(event);
              },
              child: const Text('Partager'),
            ),
          ],
          if (isMine && !event.redacted) ...[
            if (event.status.isSent)
              CupertinoActionSheetAction(
                onPressed: () {
                  Navigator.pop(context);
                  _montrerInformations(event);
                },
                child: const Text('Informations'),
              ),
            // Comme sur Android : rien à remplacer tant qu'il n'est pas parti,
            // la modification se perdait.
            if (event.status.isSent)
              CupertinoActionSheetAction(
                onPressed: () {
                  Navigator.pop(context);
                  _showEditDialog(event);
                },
                child: const Text('Modifier'),
              ),
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () {
                Navigator.pop(context);
                _confirmDelete(event);
              },
              child: const Text('Supprimer'),
            ),
          ],
          if (!isMine) ...[
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(context);
                _signalerMessage(event);
              },
              child: const Text('Signaler ce message'),
            ),
            // Le canal officiel ne se bloque pas : il se met en sourdine.
            if (!event.room.estCanalOfficiel)
              CupertinoActionSheetAction(
                isDestructiveAction: true,
                onPressed: () {
                  Navigator.pop(context);
                  _bloquer(event.senderId);
                },
                child: const Text('Bloquer cette personne'),
              ),
          ],
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
      ),
    );
  }

  /// Symboles proposés d'un geste, en tête du menu d'un message.
  ///
  /// ✅ et ❌ n'y sont pas par goût : un agent qui demande une validation
  /// propose précisément ces deux-là, et sans eux il faut lui répondre en
  /// tapant une commande.
  static const _reactionsRapides = ['👍', '❤️', '😂', '😮', '✅', '❌'];

  /// Envoie la valeur d'un bouton proposé par un bot.
  ///
  /// Un message ordinaire, et non une réaction : c'est ce que l'agent attend
  /// quand il écrit « réponds valider ou invalider », et cela reste lisible
  /// dans le fil, où l'on voit ce que l'on a répondu.
  /// Répond à un bouton : la **valeur** part à l'agent, le **libellé**
  /// s'affiche dans la conversation.
  ///
  /// L'agent attend « !cancel » ; l'utilisateur, lui, a appuyé sur
  /// « ❌ Annuler » et doit relire son geste, pas une commande. Les deux
  /// voyagent donc dans le même message : le corps porte la valeur, un champ
  /// à nous porte le libellé. Les autres clients Matrix ne voient que la
  /// valeur, ce qui reste juste.
  Future<void> _repondreAuBouton(
    String texte,
    String valeur, {
    String? questionId,
  }) async {
    try {
      await ref
          .read(matrixServiceProvider)
          .repondreParBouton(
            roomId: widget.conversationId,
            valeur: valeur,
            libelle: texte,
            questionId: questionId,
          );
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Envoi impossible : $e')));
      }
    }
  }

  Future<void> _reagir(matrix.Event event, String symbole) async {
    try {
      await ref
          .read(matrixServiceProvider)
          .basculerReaction(widget.conversationId, event, symbole, _timeline);
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Réaction impossible : $e')));
      }
    }
  }

  /// Rangée de symboles à poser d'un appui, en tête du menu.
  ///
  /// Le `Material` transparent ne dessine rien : il fournit aux `InkWell` le
  /// support qu'ils exigent. Sur iOS la rangée est posée dans une feuille
  /// Cupertino, qui n'en a pas, et sans lui chaque symbole levait « No
  /// Material widget found » : la rangée s'affichait en bloc d'erreur rouge,
  /// alors qu'elle est la façon de répondre d'un appui à un agent.
  Widget _rangeeReactions(matrix.Event event) {
    return Material(
      type: MaterialType.transparency,
      child: _rangeeReactionsContenu(event),
    );
  }

  Widget _rangeeReactionsContenu(matrix.Event event) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          for (final symbole in _reactionsRapides)
            InkWell(
              onTap: () {
                Navigator.pop(context);
                unawaited(_reagir(event, symbole));
              },
              borderRadius: BorderRadius.circular(999),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Text(symbole, style: const TextStyle(fontSize: 26)),
              ),
            ),
          // Tous les autres, comme sur WhatsApp ou Signal.
          IconButton(
            tooltip: 'Autre emoji',
            icon: const Icon(Icons.add_reaction_outlined),
            onPressed: () async {
              Navigator.pop(context);
              final symbole = await choisirEmoji(context);
              if (symbole != null && symbole.isNotEmpty && mounted) {
                unawaited(_reagir(event, symbole));
              }
            },
          ),
        ],
      ),
    );
  }

  void _montrerInformations(matrix.Event event) {
    feuilleAdaptative<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => InformationsMessage(event: event),
    );
  }

  void _showMaterialMessageOptions(matrix.Event event, bool isMine) {
    feuilleAdaptative(
      context: context,
      // Une feuille du bas s'arrête par défaut aux 9/16 de l'écran : sur un de
      // ses propres messages photo, une dizaine d'entrées, et celles du bas
      // étaient coupées, sans moyen de les atteindre (relevé le 2026-10-24).
      // La feuille prend donc la hauteur de son contenu, et défile au-delà.
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!event.redacted && _peutEcrire) _rangeeReactions(event),
              if (_peutEcrire)
                ListTile(
                  leading: const Icon(Icons.reply),
                  title: const Text('Répondre'),
                  onTap: () {
                    Navigator.pop(context);
                    _setReplyTo(event);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.copy),
                title: const Text('Copier'),
                onTap: () {
                  Navigator.pop(context);
                  _copierMessage(event);
                },
              ),
              // Pour n'en copier qu'un morceau : « Copier » prend tout, ce qui
              // ne convient pas quand on veut juste une adresse ou une date au
              // milieu d'un long message.
              if (_texteAffiche(event).trim().isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.text_fields),
                  title: const Text('Sélectionner le texte'),
                  onTap: () {
                    Navigator.pop(context);
                    ouvrirSelectionTexte(context, _texteAffiche(event));
                  },
                ),
              if (_lisibleAVoixHaute(event))
                ListTile(
                  leading: Icon(
                    _enLecture(event)
                        ? Icons.stop_circle_outlined
                        : Icons.volume_up_outlined,
                  ),
                  title: Text(
                    _enLecture(event)
                        ? 'Arrêter la lecture'
                        : 'Lire à voix haute',
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    _basculerLecture(event);
                  },
                ),
              if (event.porteUnFichier) ...[
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: Text(
                    event.isImageMessage || event.isVideoMessage
                        ? 'Enregistrer dans la galerie'
                        : 'Enregistrer',
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    _enregistrerPieceJointe(event);
                  },
                ),
                ListTile(
                  leading: Icon(Icons.adaptive.share),
                  title: const Text('Partager'),
                  onTap: () {
                    Navigator.pop(context);
                    _partagerPieceJointe(event);
                  },
                ),
              ],
              if (isMine && !event.redacted) ...[
                // Quand il est parti, et qui l'a lu : rien à dire d'un message
                // que le serveur n'a pas encore accepté.
                if (event.status.isSent)
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: const Text('Informations'),
                    onTap: () {
                      Navigator.pop(context);
                      _montrerInformations(event);
                    },
                  ),
                // Pas de « Modifier » sur un message qui n'est jamais parti :
                // une édition remplace un événement du serveur, et il n'y en a
                // aucun à remplacer. L'entrée ne pouvait qu'échouer.
                if (event.status.isSent)
                  ListTile(
                    leading: const Icon(Icons.edit),
                    title: const Text('Modifier'),
                    onTap: () {
                      Navigator.pop(context);
                      _showEditDialog(event);
                    },
                  ),
                ListTile(
                  leading: Icon(
                    Icons.delete,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  title: Text(
                    'Supprimer',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    _confirmDelete(event);
                  },
                ),
              ],
              if (!isMine) ...[
                ListTile(
                  leading: const Icon(Icons.flag_outlined),
                  title: const Text('Signaler ce message'),
                  onTap: () {
                    Navigator.pop(context);
                    _signalerMessage(event);
                  },
                ),
                // Le canal officiel ne se bloque pas : il se met en sourdine.
                if (!event.room.estCanalOfficiel)
                  ListTile(
                    leading: Icon(
                      Icons.block,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(
                      'Bloquer cette personne',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      _bloquer(event.senderId);
                    },
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Signale un message à l'administrateur du serveur.
  ///
  /// Dans une conversation chiffrée, le serveur ne verra pas le message
  /// signalé : seuls son identifiant, sa room et le motif saisi lui
  /// parviennent. C'est peu, mais c'est tout ce qu'un service qui ne lit pas
  /// les messages peut transmettre, et cela suffit pour agir sur un compte.
  Future<void> _signalerMessage(matrix.Event event) async {
    final controleur = TextEditingController();
    final motif = await showAdaptiveDialog<String>(
      context: context,
      builder: (context) => DialogueAdaptatif(
        title: const Text('Signaler ce message'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              "Le signalement part à l'équipe de modération. Le message étant "
              'chiffré, elle ne pourra pas le lire : décrivez donc le problème.',
            ),
            const SizedBox(height: RempartTokens.espaceL),
            TextField(
              controller: controleur,
              autofocus: true,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: 'Harcèlement, contenu illicite, usurpation...',
              ),
            ),
          ],
        ),
        actions: [
          ActionDialogue(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuler'),
          ),
          ActionDialogue(
            principale: true,
            onPressed: () => Navigator.pop(context, controleur.text.trim()),
            child: const Text('Signaler'),
          ),
        ],
      ),
    );
    controleur.dispose();
    if (motif == null || motif.isEmpty || !mounted) return;

    try {
      await ref
          .read(matrixServiceProvider)
          .signalerMessage(event.room.id, event.eventId, motif: motif);
      _signaler('Signalement envoyé');
    } catch (e) {
      _signaler('Signalement impossible : $e');
    }
  }

  /// Bloque l'auteur d'un message : ses messages cessent d'arriver et les
  /// tête-à-tête avec lui sont quittés.
  Future<void> _bloquer(String mxid) async {
    final nom = ref.read(matrixServiceProvider).client?.userID == mxid
        ? 'vous-même'
        : _nomDe(mxid);
    final confirme = await showAdaptiveAlert<bool>(
      context: context,
      title: 'Bloquer $nom',
      content:
          'Vous ne recevrez plus ses messages et les conversations en '
          'tête-à-tête avec cette personne seront quittées. Vous pourrez la '
          'débloquer depuis les réglages.',
      cancelText: 'Annuler',
      confirmText: 'Bloquer',
      isDestructive: true,
    );
    if (confirme != true || !mounted) return;

    try {
      await ref.read(matrixServiceProvider).bloquerUtilisateur(mxid);
      ref.read(matrixStateNotifierProvider.notifier).state++;
      _signaler('$nom a été bloqué');
    } catch (e) {
      _signaler('Blocage impossible : $e');
    }
  }

  /// Nom affiché d'un participant, jamais son identifiant.
  ///
  /// Le profil Supabase d'abord (référence des noms), puis le nom Matrix
  /// (seul renseigné pour les bots), puis ce que la room garde en mémoire.
  /// En dernier recours un mot neutre : un « u_cac4cfdb367a... » dans
  /// « X a été bloqué » ne veut rien dire pour qui le lit.
  String _nomDe(String mxid) {
    final resolu = ref.read(nomContactProvider(mxid));
    if (resolu != null) return resolu;

    final memoire = _timeline?.room
        .unsafeGetUserFromMemoryOrFallback(matrix.UserId(mxid))
        .nomLisible;
    if (memoire != null) return memoire;

    return 'ce contact';
  }

  void _showEditDialog(matrix.Event event) {
    final texteCourant = _texteAffiche(event);
    final controller = TextEditingController(text: texteCourant);

    void valider(BuildContext context) {
      final newContent = controller.text.trim();
      Navigator.pop(context);
      if (newContent.isEmpty || newContent == texteCourant) return;
      // Sans attendre : hors ligne l'envoi dure jusqu'au retour du réseau, et
      // le dialogue restait ouvert, chaque appui renvoyant la modification.
      // parseCommands: false, sinon un « /leave » quitte le salon.
      unawaited(
        ref
            .read(roomProvider(widget.conversationId))
            ?.sendTextEvent(
              newContent,
              editEventId: event.eventId,
              parseCommands: false,
            )
            .then(
              (_) {},
              onError: (Object e) => _signaler('Modification impossible : $e'),
            ),
      );
    }

    if (estIOS) {
      showCupertinoDialog(
        context: context,
        builder: (context) => CupertinoAlertDialog(
          title: const Text('Modifier le message'),
          content: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: CupertinoTextField(
              controller: controller,
              autofocus: true,
              maxLines: null,
              placeholder: 'Message...',
            ),
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuler'),
            ),
            CupertinoDialogAction(
              onPressed: () => valider(context),
              child: const Text('Modifier'),
            ),
          ],
        ),
      );
    } else {
      showAdaptiveDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Modifier le message'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLines: null,
            decoration: const InputDecoration(hintText: 'Message...'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => valider(context),
              child: const Text('Modifier'),
            ),
          ],
        ),
      );
    }
  }

  /// Efface un message, et **dit** quand elle n'y arrive pas.
  ///
  /// L'échec était muet : la demande partait dans le vide depuis un
  /// `onPressed` asynchrone dont personne ne lisait l'issue, et le message
  /// restait à l'écran sans un mot. Un « Supprimer » qui ne supprime pas et
  /// ne s'en explique pas se relit comme une application cassée.
  Future<void> _supprimerMessage(matrix.Event event) async {
    try {
      await ref.read(matrixServiceProvider).supprimerMessage(event);
    } catch (e) {
      _signaler('Suppression impossible : $e');
    }
  }

  /// [groupe] : les médias d'un album pas encore parti, retirés ensemble.
  void _confirmDelete(matrix.Event event, {List<matrix.Event>? groupe}) {
    void supprimer() {
      for (final message in groupe ?? [event]) {
        unawaited(_supprimerMessage(message));
      }
    }

    if (estIOS) {
      showCupertinoDialog(
        context: context,
        builder: (context) => CupertinoAlertDialog(
          title: const Text('Supprimer le message'),
          content: const Text(
            'Êtes-vous sûr de vouloir supprimer ce message ?',
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuler'),
            ),
            CupertinoDialogAction(
              isDestructiveAction: true,
              onPressed: () {
                Navigator.pop(context);
                supprimer();
              },
              child: const Text('Supprimer'),
            ),
          ],
        ),
      );
    } else {
      showAdaptiveDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Supprimer le message'),
          content: const Text(
            'Êtes-vous sûr de vouloir supprimer ce message ?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(context);
                supprimer();
              },
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              child: const Text('Supprimer'),
            ),
          ],
        ),
      );
    }
  }

  /// Va chercher la suite de l'historique quand les messages anciens
  /// approchent du bas de la pile.
  ///
  /// La liste est inversée : plus l'index est grand, plus le message est
  /// ancien. Sans ce déclencheur, la timeline restait figée aux 50 événements
  /// demandés au premier chargement, et remonter plus loin était impossible.
  void _surDefilement() {
    final positions = _itemPositionsListener.itemPositions.value;
    final auBas = positions.isEmpty || positions.any((p) => p.index == 0);
    if (auBas != _auBasDuFil) setState(() => _auBasDuFil = auBas);
    if (!_isSearching) _retenirOuLiberer(positions);
    if (_isSearching || _chargementHistorique) return;
    if (_echecHistorique || _pagesVides >= _pagesVidesMax) return;
    if (positions.isEmpty) return;
    final plusAncienVisible = positions
        .map((p) => p.index)
        .reduce((a, b) => a > b ? a : b);
    if (plusAncienVisible >= _bulles - 5) {
      unawaited(_chargerPlusHistorique());
    }
  }

  /// Rend vrai quand un palier d'historique est arrivé : le balayage de la
  /// recherche s'arrête sur un échec au lieu de croire la conversation lue.
  Future<bool> _chargerPlusHistorique() async {
    final timeline = _timeline;
    if (timeline == null ||
        _chargementHistorique ||
        !timeline.canRequestHistory) {
      return false;
    }
    setState(() {
      _chargementHistorique = true;
      _echecHistorique = false;
    });
    final avant = _messages().length;
    final recus = timeline.events.length;
    final jeton = timeline.room.prev_batch;
    try {
      await timeline.requestHistory(historyCount: 50);
      if (_messages().length > avant) {
        _pagesVides = 0;
      } else if (timeline.events.length > recus ||
          timeline.room.prev_batch == jeton) {
        _pagesVides++;
      }
      debugPrint(
        'ChatScreen: historique chargé, events = ${timeline.events.length}',
      );
      return true;
    } catch (e) {
      debugPrint("ChatScreen: erreur de chargement d'historique: $e");
      _echecHistorique = true;
      return false;
    } finally {
      if (mounted) setState(() => _chargementHistorique = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = ref.watch(roomProvider(widget.conversationId));
    final currentUserId = ref.watch(currentMatrixUserIdProvider);
    // Les accusés de lecture n'appartiennent pas à la timeline : sans écouter
    // le sync, les coches resteraient dans l'état où elles ont été peintes.
    ref.watch(syncTickProvider);

    if (room == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Conversation')),
        body: const Center(child: Text('Room non trouvée')),
      );
    }

    // Filtrer les messages (pas les événements système)
    final messages = _messages();

    // En recherche, la liste ne montre que les messages correspondants.
    final fil = filRetenu<matrix.Event>(
      messages,
      _connus,
      cle: cleMedia,
      dIci: partiDIci,
    );
    _retenus = messages.length - fil.length;
    final events = _isSearching ? _filtrerRecherche(messages) : fil;
    // Les photos d'un même envoi se rassemblent en une bulle. Calculé ici, une
    // fois par construction du fil, et non dans chaque tuile : le groupe d'un
    // message dépend de ses voisins.
    final groupes = grouperParAlbum(events);
    _bulles = groupes.length;
    return _buildEcran(
      room,
      events,
      groupes,
      currentUserId,
      // Sur tout le fil chargé, pas seulement les résultats d'une recherche :
      // la réponse n'y figure pas forcément.
      reponsesAuxBoutons(messages, currentUserId),
    );
  }

  /// Ce qui est au-dessus du message le plus ancien : la suite en cours, à
  /// redemander, ou le début. Jamais une fin muette.
  Widget _hautDuFil() {
    final timeline = _timeline!;
    if (_chargementHistorique) {
      return const Padding(
        padding: EdgeInsets.all(RempartTokens.espaceM),
        child: Center(child: CircularProgressIndicator.adaptive()),
      );
    }
    void charger() {
      _pagesVides = 0;
      unawaited(_chargerPlusHistorique());
    }

    final theme = Theme.of(context);
    Text note(String texte) => Text(
      texte,
      textAlign: TextAlign.center,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    return Padding(
      padding: const EdgeInsets.all(RempartTokens.espaceS),
      child: Column(
        children: [
          if (_echecHistorique) ...[
            note('Messages plus anciens non chargés'),
            TextButton(onPressed: charger, child: const Text('Réessayer')),
          ] else if (timeline.canRequestHistory)
            TextButton(
              onPressed: charger,
              child: const Text('Charger les messages plus anciens'),
            )
          else if (_messagesMasques())
            note(_nonLisibles)
          else
            note(
              timeline.events.any(
                    (e) => e.type == matrix.EventTypes.RoomCreate,
                  )
                  ? 'Début de la conversation'
                  : 'Les messages plus anciens ne sont pas disponibles',
            ),
        ],
      ),
    );
  }

  /// L'écran, identique sur les deux plateformes.
  ///
  /// Voir la note de `ConversationsScreen` : un seul dessin, des interactions
  /// adaptatives. iOS gardait ici une barre de navigation classique et une
  /// saisie collée au bas, sans le fond motivé ni les pastilles flottantes
  /// dessinés par la refonte.
  Widget _buildEcran(
    matrix.Room room,
    List<matrix.Event> events,
    List<List<matrix.Event>> groupes,
    String? currentUserId,
    Map<String, String> reponsesBoutons,
  ) {
    // En-tête flottant : rien ne le pousse, il se pose PAR-DESSUS le fil. On
    // réserve donc sa hauteur en rembourrage de liste, sinon le message le
    // plus récent naît caché dessous.
    final hautSecurite = MediaQuery.paddingOf(context).top;
    final hauteurEntete =
        hautSecurite +
        RempartTokens.espaceS +
        _hauteurPilule +
        RempartTokens.espaceS +
        _hauteurBandeau +
        RempartTokens.espaceS;

    return Scaffold(
      body: FondRempart(
        child: Stack(
          children: [
            // Sur un écran très large, le fil est centré et borné : sans
            // cela mon message colle au bord droit et la réponse au bord
            // gauche, à un demi-mètre de là. On ne lit plus une conversation
            // mais deux colonnes qui se font face.
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _largeurMaxFil),
                child: Column(
                  children: [
                    // Liste des messages
                    Expanded(
                      child: _avecRetourEnBas(_timeline == null
                          ? const Center(
                              child: CircularProgressIndicator.adaptive(),
                            )
                          : events.isEmpty &&
                                (_isSearching || !_timeline!.canRequestHistory)
                          ? (_isSearching
                                // Sous l'en-tête, qui couvrait l'icône sur un
                                // petit écran clavier ouvert.
                                ? Padding(
                                    padding: EdgeInsets.only(
                                      top: hauteurEntete,
                                    ),
                                    child: _buildAucunResultat(context),
                                  )
                                : _buildEmptyState(context))
                          // Panneau d'un agent déplié : le fil s'arrête sous
                          // lui, et le fond se voit derrière l'avatar. Un voile
                          // plein le cachait, et dessinait une bande sombre où
                          // le fil transparaissait (REMPART-54). Le découpage
                          // reste en place replié, à zéro : l'ôter recréerait
                          // la liste, et perdrait sa position.
                          : TweenAnimationBuilder<double>(
                              tween: Tween(
                                end: _panneauDeplie(room)
                                    ? _basDuPanneau(hautSecurite)
                                    : 0,
                              ),
                              duration: dureeAnimation(
                                context,
                                const Duration(milliseconds: 250),
                              ),
                              curve: Curves.easeOutCubic,
                              builder: (context, haut, liste) => ClipRect(
                                clipper: _CoupeHaut(haut),
                                child: liste,
                              ),
                              child: ScrollablePositionedList.builder(
                              itemScrollController: _itemScrollController,
                              itemPositionsListener: _itemPositionsListener,
                              // En recherche, les résultats se lisent du haut (les
                              // plus récents en premier) ; hors recherche, la
                              // timeline part du bas.
                              reverse: !_isSearching,
                              // Le fil passe sous l'en-tête translucide : on le
                              // décale d'autant, sinon le message le plus ancien
                              // naît caché derrière la barre.
                              padding: EdgeInsets.only(
                                top: hauteurEntete + RempartTokens.espaceS,
                                bottom: RempartTokens.espaceS,
                              ),
                              // Hors recherche, un élément de plus coiffe le
                              // fil : ce qu'il reste au-dessus.
                              itemCount:
                                  groupes.length + (_isSearching ? 0 : 1),
                              itemBuilder: (context, index) {
                                if (index == groupes.length) {
                                  return _hautDuFil();
                                }
                                // Les médias d'un même envoi tiennent dans une seule
                                // bulle : le premier porte le groupe, les autres
                                // l'accompagnent.
                                final groupe = groupes[index];
                                final event = groupe.first;
                                final isMine = event.senderId == currentUserId;

                                // Afficher l'avatar si le message précédent est d'un autre utilisateur
                                final showAvatar =
                                    index == groupes.length - 1 ||
                                    groupes[index + 1].first.senderId !=
                                        event.senderId;

                                final brute = MessageBubble(
                                  event: event,
                                  album: groupe.length > 1 ? groupe : null,
                                  // Chaque photo d'un album s'ouvre sur
                                  // elle-même ; en recherche, l'appui
                                  // remonte à la bulle, qui ramène au
                                  // message.
                                  onOuvrirImage: _isSearching
                                      ? null
                                      : (media) => media.isVideoMessage
                                            ? _ouvrirVideo(media)
                                            : _ouvrirImage(
                                                media,
                                                album: groupe,
                                              ),
                                  timeline: _timeline,
                                  isMine: isMine,
                                  onReagir: (symbole) =>
                                      _reagir(event, symbole),
                                  reactionsPermises: _peutEcrire,
                                  onLire: _lisibleAVoixHaute(event)
                                      ? () => _basculerLecture(event)
                                      : null,
                                  onDoubleTap:
                                      !isMine && _peutEcrire && !_isSearching
                                      // Bascule : sur un message déjà
                                      // aimé, le double appui retire
                                      // le j'aime.
                                      ? () => unawaited(
                                          _reagir(
                                            event,
                                            ref.read(emojiJaimeProvider),
                                          ),
                                        )
                                      : null,
                                  onBouton: (texte, valeur) =>
                                      _repondreAuBouton(
                                        texte,
                                        valeur,
                                        questionId: event.eventId,
                                      ),
                                  reponseBouton: reponsesBoutons[event.eventId],
                                  showAvatar: showAvatar,
                                  highlighted:
                                      event.eventId == _highlightedEventId,
                                  // En recherche, toucher un résultat le replace dans
                                  // le fil ; sinon une image s'ouvre en grand, et un
                                  // fichier en aperçu.
                                  onTap: _isSearching
                                      ? () => _sauterAuMessage(event)
                                      : (event.isImageMessage
                                            ? () => _ouvrirImage(
                                                groupe.last,
                                                album: groupe.length > 1
                                                    ? groupe
                                                    : null,
                                              )
                                            : event.isVideoMessage
                                            ? () => _ouvrirVideo(event)
                                            : event.isFileMessage
                                            ? () => _ouvrirFichier(event)
                                            : null),
                                  onLongPress: () => _showMessageOptions(event),
                                  onReessayer: () {
                                    for (final media in groupe) {
                                      if (media.status.isError) {
                                        ref
                                            .read(matrixServiceProvider)
                                            .renvoyer(media);
                                      }
                                    }
                                  },
                                  onSupprimerEnvoi: () => _confirmDelete(
                                    event,
                                    groupe: [
                                      for (final media in groupe)
                                        if (!media.status.isSent) media,
                                    ],
                                  ),
                                  // La citation etait deja tactile, mais le rappel
                                  // n'etait passe nulle part : l'appui ne faisait
                                  // rien.
                                  onReplyTap: () => _remonterALaCitation(event),
                                );

                                // Glisser vers la droite pour répondre, sauf en
                                // recherche : on y consulte, on n'y écrit pas.
                                final bulle = _isSearching || !_peutEcrire
                                    ? brute
                                    : GlisserPourRepondre(
                                        onRepondre: () => _setReplyTo(event),
                                        child: brute,
                                      );

                                // Séparateur de jour. La liste est inversée : le
                                // message plus ancien est à l'index suivant, et le
                                // séparateur se place au-dessus de la bulle.
                                if (_isSearching) return bulle;
                                final precedent = index == groupes.length - 1
                                    ? null
                                    : groupes[index + 1].first;
                                final nouveauJour =
                                    precedent == null ||
                                    !_memeJour(
                                      precedent.originServerTs,
                                      event.originServerTs,
                                    );
                                if (!nouveauJour) return bulle;
                                return Column(
                                  children: [
                                    _SeparateurDate(date: event.originServerTs),
                                    bulle,
                                  ],
                                );
                              },
                            ),
                            ),
                    )),

                    if (!_isSearching) _indicateurActivite(room),

                    if (_envoiPieceJointe) _buildBandeauEnvoi(),

                    // Barre de saisie (masquée en recherche : on consulte, on n'écrit pas)
                    if (!_isSearching && !room.peutEcrire)
                      _MentionLectureSeule(room: room)
                    else if (!_isSearching)
                      MessageInput(
                        onSend: _sendMessage,
                        commandes: _commandesDuBot(room),
                        replyTo: _replyTo,
                        onCancelReply: _cancelReply,
                        onAttachmentPressed: _choisirPieceJointe,
                        onTyping: _signalerSaisie,
                        onEnregistrement: _signalerEnregistrement,
                        room: room,
                        onVocal: _envoyerVocal,
                        controleur: _saisie,
                        focusNode: _focusSaisie,
                      ),
                  ],
                ),
              ),
            ),
            _voileHaut(room, hautSecurite),
            _enteteFlottante(room, events, hautSecurite),
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _survolDepot ? 1 : 0,
                  duration: dureeAnimation(
                    context,
                    const Duration(milliseconds: 150),
                  ),
                  child: const _VoileDepot(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Voile dégradé sous la barre d'état, derrière les pastilles.
  ///
  /// Le fil défile sous l'en-tête, c'est voulu. Mais sans ce voile il remonte
  /// aussi jusque dans la barre d'état : sur iPhone, une bulle venait se
  /// télescoper avec l'heure et l'îlot dynamique. Un aplat opaque ferait une
  /// barre, ce que la refonte a précisément retiré ; un dégradé qui s'éteint
  /// juste sous les pastilles suffit à décoller le texte du système.
  Widget _voileHaut(matrix.Room room, double hautSecurite) {
    // Panneau d'un agent déplié : pas de voile. Le fil s'arrête sous le
    // panneau (`_CoupeHaut`), et le fond doit se voir derrière l'avatar.
    final voile = Theme.of(context).colorScheme.surface.withValues(
      alpha: _panneauDeplie(room) ? 0 : 0.92,
    );
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: AnimatedContainer(
          duration: dureeAnimation(context, const Duration(milliseconds: 250)),
          curve: Curves.easeOutCubic,
          height: hautSecurite + _hauteurPilule,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                voile,
                voile.withValues(alpha: voile.a * 0.5),
                voile.withValues(alpha: 0),
              ],
              stops: const [0, 0.5, 1],
            ),
          ),
        ),
      ),
    );
  }



  /// En-tête à la Telegram : des pastilles posées sur le fil, et non une
  /// barre pleine largeur.
  ///
  /// Chaque pastille floute ce qui passe dessous : on continue de voir le
  /// motif et les bulles glisser derrière, ce qu'une barre opaque, même
  /// teintée, ne donne pas.
  Widget _enteteFlottante(
    matrix.Room room,
    List<matrix.Event> events,
    double hautSecurite,
  ) {
    final theme = Theme.of(context);

    // Bornée et centrée comme le fil et la barre de saisie : sur un écran
    // large, l'en-tête courait sinon d'un bord à l'autre de la fenêtre au-dessus
    // d'une conversation qui s'arrêtait à 1100 points, et les trois bandes ne
    // se lisaient plus comme une seule colonne. Même marge de 8 points que la
    // barre de saisie, donc leurs bords coïncident exactement.
    //
    // `Align` et non `Center` : l'en-tête reste collé en haut, et les marges
    // laissées vides de part et d'autre ne captent aucun toucher, le fil
    // dessous continue de défiler.
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _largeurMaxFil),
        child: _enteteBornee(room, events, hautSecurite, theme),
      ),
    );
  }

  Widget _enteteBornee(
    matrix.Room room,
    List<matrix.Event> events,
    double hautSecurite,
    ThemeData theme,
  ) {
    final mxid = room.otherUserMxid;
    final monBot = mxid == null
        ? null
        : ref.watch(mesBotsProvider).value?[mxid];
    final agent = _aUnPanneau(room);
    final deplie = _panneauDeplie(room);
    return Padding(
      padding: EdgeInsets.only(
        top: hautSecurite + RempartTokens.espaceS,
        left: RempartTokens.espaceS,
        right: RempartTokens.espaceS,
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Column(
            children: [
              Row(
                children: [
                  _Pastille(
                    child: IconButton(
                      icon: Icon(iconeRetour),
                      tooltip: 'Retour',
                      onPressed: () {
                        // En recherche, le retour ferme d'abord la recherche.
                        if (_isSearching) {
                          _fermerRecherche();
                          return;
                        }
                        if (widget.enPanneau) {
                          ref.read(selectedRoomIdProvider.notifier).state = null;
                          return;
                        }
                        // `go` et non `pop` : le retour doit ramener à l'accueil
                        // d'où qu'on vienne (notification, lien, liste).
                        context.go('/home');
                      },
                    ),
                  ),
                  const SizedBox(width: RempartTokens.espaceS),
                  if (deplie)
                    const Spacer()
                  else
                    Expanded(
                      child: _Pastille(
                        child: SizedBox(
                          height: _hauteurPilule,
                          child: Padding(
                            // L'avatar se loge dans l'arrondi de la capsule, à égale
                            // distance de son bord : les deux cercles sont concentriques.
                            padding: EdgeInsets.only(
                              left: _isSearching
                                  ? RempartTokens.espaceM
                                  : (_hauteurPilule - _tailleAvatarEnTete) / 2,
                              right: RempartTokens.espaceM,
                            ),
                            child: _isSearching
                                ? TextField(
                                    controller: _searchController,
                                    focusNode: _focusRecherche,
                                    textInputAction: TextInputAction.search,
                                    onChanged: _surRecherche,
                                    decoration: const InputDecoration(
                                      hintText: 'Rechercher dans la conversation',
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      filled: false,
                                      isCollapsed: true,
                                    ),
                                  )
                                : _buildAppBarTitle(room, isIOS: false),
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(width: RempartTokens.espaceS),
                  if (_isSearching)
                    _Pastille(
                      child: IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: 'Fermer la recherche',
                        onPressed: _fermerRecherche,
                      ),
                    )
                  else ...[
                    _Pastille(
                      child: IconButton(
                        icon: const Icon(Icons.search),
                        tooltip: 'Rechercher dans la conversation',
                        onPressed: _ouvrirRecherche,
                      ),
                    ),
                    const SizedBox(width: RempartTokens.espaceS),
                    _Pastille(
                      child: MenuAdaptatif<String>(
                        tooltip: MaterialLocalizations.of(context).showMenuTooltip,
                        onSelected: (value) {
                          if (value == 'mute') {
                            unawaited(_basculerSourdine(room));
                          } else if (value == 'info') {
                            _ouvrirFiche(room);
                          } else if (value == 'config' && monBot != null) {
                            unawaited(_configurerBot(monBot));
                          } else if (value == 'acces' && monBot != null) {
                            unawaited(
                              context.push('/my-bots/${monBot.botId}/acces'),
                            );
                          }
                        },
                        entrees: [
                          EntreeMenu(
                            valeur: 'mute',
                            libelle: _estEnSourdine(room)
                                ? 'Réactiver les notifications'
                                : 'Mettre en sourdine',
                          ),
                          // Le canal officiel n'a rien à modifier : ni membres, ni
                          // nom, ni départ.
                          if (!room.estCanalOfficiel)
                            EntreeMenu(
                              valeur: 'info',
                              libelle: room.otherUserMxid != null
                                  ? 'Infos du contact'
                                  : 'Infos du groupe',
                            ),
                          // Seul le propriétaire configure un bot : l'entrée ne
                          // paraît que pour les siens (« Mes bots »).
                          if (monBot != null)
                            const EntreeMenu(
                              valeur: 'config',
                              libelle: 'Configurer le bot',
                            ),
                          if (monBot?.acces != null)
                            EntreeMenu(
                              valeur: 'acces',
                              libelle: 'Qui peut lui écrire',
                              icone: Icons.how_to_reg_outlined,
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              // La place du panneau, posé par-dessus (voir plus bas) : l'avatar
              // déborde sur la rangée des boutons.
              if (agent)
                AnimatedSize(
                  duration: dureeAnimation(
                    context,
                    const Duration(milliseconds: 250),
                  ),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: SizedBox(
                    width: double.infinity,
                    height: deplie
                        ? PanneauAgent.hauteur(_tailleAvatarPanneau(context)) -
                              _hauteurPilule
                        : 0,
                  ),
                ),
              const SizedBox(height: RempartTokens.espaceS),
              // Bandeau : chiffrement, ou compte des résultats en recherche.
              _Pastille(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: RempartTokens.espaceS,
                  ),
                  child: _isSearching
                      ? _bandeauRecherche(theme, events.length)
                      : _aReparer
                          ? _bandeauReparation(theme)
                          : EncryptionBanner(room: room, avecFond: false),
                ),
              ),
            ],
          ),
          // L'avatar centré entre les boutons, grand, son nom dessous ; le
          // reste de la largeur laisse passer les touchers vers la rangée.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: AnimatedSwitcher(
              duration: dureeAnimation(
                context,
                const Duration(milliseconds: 200),
              ),
              child: deplie && mxid != null
                  ? Center(
                      child: PanneauAgent(
                        room: room,
                        mxid: mxid,
                        nom:
                            ref.watch(nomContactProvider(mxid)) ??
                            room.displayName,
                        taille: _tailleAvatarPanneau(context),
                        pastille: (enfant) => _Pastille(child: enfant),
                        onTapNom: () => _ouvrirFiche(room),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }

  /// Hauteur des pastilles de l'en-tête flottant.
  static const _hauteurPilule = 52.0;

  /// Assez grand pour qu'on voie s'animer l'avatar d'un agent.
  static const _tailleAvatarEnTete = 44.0;

  /// Hauteur du bandeau posé sous elles (chiffrement ou recherche).
  static const _hauteurBandeau = 32.0;

  /// Un agent au kit animé a un panneau sous la rangée du haut.
  bool _aUnPanneau(matrix.Room room) {
    final mxid = room.otherUserMxid;
    return !_isSearching &&
        mxid != null &&
        ref.watch(kitAvatarProvider(mxid)).value != null;
  }

  /// Il se replie en pastille pour laisser la place : clavier ouvert, ou
  /// historique remonté.
  bool _panneauDeplie(matrix.Room room) =>
      _aUnPanneau(room) &&
      _auBasDuFil &&
      MediaQuery.viewInsetsOf(context).bottom == 0;

  /// L'avatar du panneau d'un agent, centré entre les boutons du haut.
  static double _tailleAvatarPanneau(BuildContext context) =>
      PanneauAgent.tailleAvatar(
        MediaQuery.sizeOf(context),
        largeurMax: _largeurMaxFil,
      );

  /// Le bas du panneau d'un agent déplié, bandeau de chiffrement compris : le
  /// fil s'arrête là.
  double _basDuPanneau(double hautSecurite) =>
      hautSecurite +
      RempartTokens.espaceS +
      PanneauAgent.hauteur(_tailleAvatarPanneau(context)) +
      RempartTokens.espaceS +
      _hauteurBandeau +
      RempartTokens.espaceS;

  static bool _memeJour(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// Bandeau d'attente pendant l'envoi d'une pièce jointe : l'upload puis le
  /// chiffrement d'un média prennent plusieurs secondes, sans quoi l'interface
  /// semblerait ne rien faire.
  Widget _buildBandeauEnvoi() {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      color: theme.colorScheme.surfaceContainerHighest,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator.adaptive(strokeWidth: 2),
              ),
              const SizedBox(width: 12),
              Text(
                _etapeEnvoi ?? 'Envoi de la pièce jointe...',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          // Un gros document prend une minute ou plus : la barre dit qu'il
          // avance, et combien il reste.
          if (_progressionEnvoi case final part?) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: part),
          ],
        ],
      ),
    );
  }

  /// Bandeau de recherche : ce qui est trouvé, jusqu'où on a lu, et de quoi
  /// arrêter la lecture de l'historique (ou la reprendre).
  Widget _bandeauReparation(ThemeData theme) => SizedBox(
        height: _hauteurBandeau,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.sync_problem, size: 14),
            const SizedBox(width: RempartTokens.espaceXs),
            Flexible(
              child: Text(
                'Des messages peuvent manquer, vérification en attente',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall,
              ),
            ),
          ],
        ),
      );

  Widget _bandeauRecherche(ThemeData theme, int nbResultats) {
    final etat = _etatRecherche;
    final arretable =
        _searchQuery.trim().isNotEmpty && etat != EtatRecherche.complete;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              texteRecherche(
                recherche: _searchQuery,
                resultats: nbResultats,
                etat: etat,
                plusAncien: _plusAncienLu,
                illisibles: _illisibles,
              ),
              style: theme.textTheme.bodySmall,
            ),
          ),
          if (arretable)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: RempartTokens.espaceS,
                ),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => etat == EtatRecherche.enCours
                  ? setState(() => _balayageArrete = true)
                  : _relancerBalayage(),
              child: Text(
                etat == EtatRecherche.enCours ? 'Arrêter' : 'Reprendre',
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }

  /// Recherche sans résultat (à ne pas confondre avec une conversation vide).
  ///
  /// Tant que l'historique n'est pas lu jusqu'au bout, l'écran dit où en est
  /// la lecture : conclure « aucun message » sur les 50 derniers serait faux.
  Widget _buildAucunResultat(BuildContext context) {
    final theme = Theme.of(context);
    final recherche = _searchQuery.trim();
    final etat = _etatRecherche;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off, size: 64, color: theme.colorScheme.outline),
            const SizedBox(height: 16),
            Text(
              recherche.isEmpty
                  ? 'Rechercher un message'
                  : titreAucunResultat(etat),
              style: theme.textTheme.titleMedium,
            ),
            if (recherche.isNotEmpty) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: RempartTokens.espaceL,
                ),
                child: Text(
                  detailAucunResultat(
                    recherche: recherche,
                    etat: etat,
                    plusAncien: _plusAncienLu,
                    illisibles: _illisibles,
                  ),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// La room est-elle en sourdine côté serveur ?
  ///
  /// L'état vit dans les règles de push du compte, pas dans l'app : il suit
  /// donc l'utilisateur d'un appareil à l'autre.
  bool _estEnSourdine(matrix.Room room) =>
      room.pushRuleState != matrix.PushRuleState.notify;

  Future<void> _basculerSourdine(matrix.Room room) async {
    final enSourdine = _estEnSourdine(room);
    try {
      await room.setPushRuleState(
        enSourdine
            ? matrix.PushRuleState.notify
            : matrix.PushRuleState.dontNotify,
      );
      if (!mounted) return;
      // La Room vit hors du graphe Riverpod : sans ce coup de pouce, le libellé
      // du menu resterait sur l'ancien état.
      ref.read(matrixStateNotifierProvider.notifier).state++;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            enSourdine
                ? 'Notifications réactivées'
                : 'Conversation mise en sourdine',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Impossible de changer la sourdine : $e')),
      );
    }
  }

  /// Configuration du bot d'en face, la même que dans « Mes bots ».
  Future<void> _configurerBot(UserBot bot) async {
    try {
      if (!await configurerBot(context, ref, bot) || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Configuration enregistrée')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Échec de la configuration : $e')));
    }
  }

  /// Fiche du contact pour un tête-à-tête, du groupe sinon.
  void _ouvrirFiche(matrix.Room room) {
    if (room.estCanalOfficiel) return;
    final contactMxid = room.otherUserMxid;
    unawaited(
      context.push(
        contactMxid != null
            ? '/user/${Uri.encodeComponent(contactMxid)}'
            : '/group/${Uri.encodeComponent(room.id)}',
      ),
    );
  }

  Widget _buildAppBarTitle(matrix.Room room, {required bool isIOS}) {
    // Le mxid du contact est relu à chaque build : la Room est mutable hors du
    // graphe Riverpod, le mémoriser figerait un état antérieur au chargement de
    // ses membres. Seule la résolution Supabase passe par un provider.
    final contactMxid = room.otherUserMxid;
    final contact = contactMxid == null
        ? null
        : ref.watch(contactProfileProvider(contactMxid)).value;
    final title = titreDeConversation(ref, room);
    final contactSupprime = contact?.deleted ?? false;
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final avatar = UserAvatar(
      name: title,
      // Priorité au profil Supabase, repli sur l'avatar Matrix.
      imageUrl: contact?.avatarUrl,
      mxc: room.avatarUri,
      client: room.client,
      size: _tailleAvatarEnTete,
      deleted: contactSupprime,
    );

    // Toucher l'en-tête ouvre la fiche : celle du contact pour un
    // tête-à-tête, celle du groupe sinon (`otherUserMxid` est null pour un
    // groupe).
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _ouvrirFiche(room),
      child: Row(
        mainAxisSize: isIOS ? MainAxisSize.min : MainAxisSize.max,
        children: [
          // Un bot de l'Atelier a un kit d'images : son avatar s'anime selon
          // ce qu'il fait (il réfléchit, travaille, parle). Les autres restent
          // fixes.
          if (contactMxid != null && !contactSupprime)
            AvatarAnime(
              room: room,
              mxid: contactMxid,
              repli: avatar,
              size: _tailleAvatarEnTete,
              agrandir: true,
            )
          else
            avatar,
          const SizedBox(width: 12),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Compte supprimé : le nom retomberait sur le localpart
                    // `u_<uuid>`. La pastille le remplace (même parti pris que
                    // dans la liste des conversations).
                    if (contactSupprime)
                      const DeletedAccountBadge()
                    else
                      Flexible(
                        child: Text(
                          title,
                          style: isIOS
                              ? TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: isDark
                                      ? CupertinoColors.white
                                      : CupertinoColors.black,
                                )
                              : Theme.of(context).textTheme.titleMedium,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    const SizedBox(width: 6),
                    EncryptionBadge(room: room),
                  ],
                ),
                _buildSousTitre(
                  room,
                  contactSupprime: contactSupprime,
                  isIOS: isIOS,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Sous-titre de l'en-tête : la saisie en cours prime sur la présence.
  ///
  /// C'est l'information la plus fraîche et la plus utile ; elle s'efface
  /// d'elle-même et rend la main à « En ligne ».
  Widget _buildSousTitre(
    matrix.Room room, {
    required bool contactSupprime,
    required bool isIOS,
  }) {
    final activite = _activite(room);
    if (activite != null) {
      return Text(
        activite.libelle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          fontStyle: FontStyle.italic,
          color: isIOS
              ? CupertinoColors.systemBlue
              : Theme.of(context).colorScheme.primary,
        ),
      );
    }

    // Compte supprimé : inutile d'interroger la présence, l'autre ne
    // reviendra pas (la pastille est déjà affichée au-dessus).
    if (contactSupprime || room.otherUserMxid == null) {
      return const SizedBox.shrink();
    }

    // Un flux, et non un instantané : la présence arrive par le sync, donc
    // après l'ouverture de l'écran. Interrogée une seule fois, elle laissait
    // un contact connecté entre-temps invisible jusqu'à ce qu'on ressorte de
    // la conversation.
    final enLigne =
        ref.watch(presenceEnLigneProvider(room.otherUserMxid!)).value ?? false;
    if (!enLigne) return const SizedBox.shrink();

    return Text(
      'En ligne',
      // Le vert de texte mesuré sur les deux plateformes : `Colors.green`
      // tenait 2,61:1, et même le vert système d'iOS, 2,22:1. Pour une icône
      // la convention d'Apple primerait ; pour un texte, la lisibilité.
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: RempartTokens.texteSucces(Theme.of(context).brightness),
      ),
    );
  }

  /// Commandes du bot d'en face, ou une liste vide.
  ///
  /// Silencieux par construction : hors tête-à-tête avec un bot connu, la
  /// frappe d'un « / » ne doit rien faire surgir.
  List<BotCommand> _commandesDuBot(matrix.Room room) {
    final mxid = room.otherUserMxid;
    if (mxid == null) return const <BotCommand>[];
    return ref.watch(commandesDesBotsProvider).value?[mxid] ??
        const <BotCommand>[];
  }

  /// Ce que font les autres membres en ce moment, ou `null` : qui écrit ou
  /// enregistre un vocal. L'enregistrement prime, c'est le plus parlant ; puis
  /// ce que les agents disent faire, plus précis que leur saisie.
  ({String libelle, bool enregistre})? _activite(matrix.Room room) {
    final enregistrent =
        ref.watch(enregistrentProvider(room.id)).value ?? const <String>[];
    final ecrivent =
        ref.watch(typingUsersProvider(room.id)).value ?? const <String>[];
    final enregistre = enregistrent.isNotEmpty;
    final contact = room.otherUserMxid;
    final agents = enregistre
        ? const <String, ActiviteAgent>{}
        : ref.watch(activiteAgentsProvider(room.id)).value ??
            const <String, ActiviteAgent>{};
    String nom(String id) => ref.watch(nomContactProvider(id)) ?? "Quelqu'un";
    if (contact != null) {
      final agent = agents[contact];
      if (agent != null) {
        return (libelle: libelleActiviteAgent(agent), enregistre: false);
      }
    } else if (agents.isNotEmpty) {
      final parNom = [
        for (final e in agents.entries) (nom: nom(e.key), activite: e.value),
      ]..sort((a, b) => a.nom.compareTo(b.nom));
      return (
        libelle: libelleActiviteGroupe(
          agents: parNom,
          autres: [
            for (final id in ecrivent)
              if (!agents.containsKey(id)) nom(id),
          ],
        ),
        enregistre: false,
      );
    }
    final ids = enregistre ? enregistrent : ecrivent;
    if (ids.isEmpty) return null;

    return (
      enregistre: enregistre,
      libelle: libelleActivite(
        direct: room.otherUserMxid != null,
        noms: [for (final id in ids) nom(id)],
        enregistre: enregistre,
      ),
    );
  }

  /// Bulle animée sous le dernier message pendant que l'autre écrit ou
  /// enregistre. Hors de la liste : un élément de plus y décalerait les
  /// positions dont dépendent la recherche et le saut vers un message cité.
  Widget _indicateurActivite(matrix.Room room) {
    final activite = _activite(room);
    if (activite == null) return const SizedBox.shrink();
    return IndicateurActivite(
      enregistre: activite.enregistre,
      libelle: activite.libelle,
    );
  }

  /// Relaie l'enregistrement d'un vocal aux autres membres.
  void _signalerEnregistrement({required bool actif}) {
    unawaited(
      ref
          .read(matrixServiceProvider)
          .signalerEnregistrement(widget.conversationId, actif: actif)
          .catchError((Object e) {
            debugPrint('Chat: signal d’enregistrement non transmis ($e)');
          }),
    );
  }

  /// Relaie l'état de saisie à Matrix (événement éphémère `m.typing`).
  void _signalerSaisie({required bool actif}) {
    unawaited(
      ref
          .read(matrixServiceProvider)
          .setTyping(widget.conversationId, isTyping: actif)
          .catchError((Object e) {
            // Sans gravité : un indicateur perdu ne justifie pas de remonter une
            // erreur à l'utilisateur.
            debugPrint('Chat: état de saisie non transmis ($e)');
          }),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final isIOS = estIOS;
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final masques = _messagesMasques();

    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            isIOS ? CupertinoIcons.chat_bubble : Icons.chat_bubble_outline,
            size: 64,
            color: isIOS
                ? CupertinoColors.systemGrey
                : Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 16),
          Text(
            masques ? 'Aucun message lisible' : 'Aucun message',
            style: isIOS
                ? TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: isDark
                        ? CupertinoColors.white
                        : CupertinoColors.black,
                  )
                : Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(
            masques ? _nonLisibles : 'Envoyez le premier message !',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: isIOS
                  ? CupertinoColors.systemGrey
                  : Theme.of(context).colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }
}

/// Séparateur de jour, en pastille posée au milieu du fil.
///
/// Sans lui, deux messages à trois semaines d'écart se suivent sans rien qui
/// marque la coupure : seule l'heure change, et elle ne dit pas quel jour.
/// Ne laisse voir le fil que sous [haut] : sous le panneau d'un agent.
class _CoupeHaut extends CustomClipper<Rect> {
  const _CoupeHaut(this.haut);

  final double haut;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, haut, size.width, size.height);

  @override
  bool shouldReclip(_CoupeHaut ancien) => ancien.haut != haut;
}

/// Voile posé sur la conversation pendant qu'on y glisse des fichiers.
class _VoileDepot extends StatelessWidget {
  const _VoileDepot();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final couleurs = theme.colorScheme;
    return ColoredBox(
      color: couleurs.surface.withValues(alpha: 0.85),
      child: Padding(
        padding: const EdgeInsets.all(RempartTokens.espaceXl),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: couleurs.primary, width: 2),
            borderRadius: BorderRadius.circular(RempartTokens.rayonCarte),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.file_download_outlined,
                  size: 48,
                  color: couleurs.primary,
                ),
                const SizedBox(height: RempartTokens.espaceM),
                Text(
                  'Déposer pour envoyer',
                  style: theme.textTheme.titleMedium,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SeparateurDate extends StatelessWidget {
  const _SeparateurDate({required this.date});

  final DateTime date;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: RempartTokens.espaceM),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: RempartTokens.espaceM,
            vertical: 5,
          ),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: theme.colorScheme.outlineVariant),
            boxShadow: RempartTokens.ombreLegere(theme.brightness),
          ),
          child: Text(
            _libelle(date),
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  String _libelle(DateTime date) {
    final maintenant = DateTime.now();
    final jour = DateTime(date.year, date.month, date.day);
    final aujourdhui = DateTime(
      maintenant.year,
      maintenant.month,
      maintenant.day,
    );
    final ecart = aujourdhui.difference(jour).inDays;
    if (ecart == 0) return "Aujourd'hui";
    if (ecart == 1) return 'Hier';
    if (ecart < 7) {
      return toBeginningOfSentenceCase(DateFormat.EEEE('fr').format(date)) ??
          '';
    }
    if (date.year == maintenant.year) {
      return DateFormat.MMMMd('fr').format(date);
    }
    return DateFormat.yMMMMd('fr').format(date);
  }
}

/// Remplace la barre de saisie d'un salon où l'on ne peut pas écrire.
class _MentionLectureSeule extends StatelessWidget {
  const _MentionLectureSeule({required this.room});

  final matrix.Room room;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(RempartTokens.espaceL),
        child: Text(
          room.estCanalOfficiel
              ? 'Seul Rempart publie ici'
              : 'Vous ne pouvez pas écrire dans cette conversation',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Pastille flottante de l'en-tête : fond translucide, flou et léger relief.
class _Pastille extends StatelessWidget {
  const _Pastille({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: DecoratedBox(
          decoration: BoxDecoration(
            // Assez opaque pour que le texte reste lisible sur une bulle
            // sombre, assez transparent pour qu'on voie ce qui passe dessous.
            color: theme.colorScheme.surface.withValues(
              alpha: theme.brightness == Brightness.dark ? 0.62 : 0.72,
            ),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
            ),
            boxShadow: RempartTokens.ombreLegere(theme.brightness),
          ),
          child: child,
        ),
      ),
    );
  }
}
