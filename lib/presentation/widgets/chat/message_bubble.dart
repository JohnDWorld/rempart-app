import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart' as matrix;

import '../../../app/theme.dart';
import '../../../core/mouvement.dart';
import '../../../core/utils/reactions.dart';
import '../../../core/utils/secret_message.dart';
import '../../../data/models/matrix_extensions.dart';
import '../../../data/providers/emoji_jaime.dart';
import '../../../data/providers/providers.dart';
import '../../../data/providers/taille_texte.dart';
import '../../../data/providers/vitesse_vocal.dart';
import '../../../data/services/cache_medias.dart';
import '../../../data/services/lecteur_vocal.dart';
import '../../../data/services/lecture_voix.dart';
import '../../../data/services/matrix_service.dart';
import '../../../data/services/transcription_vocale.dart';
import '../adaptive/adaptive.dart';
import '../common/avatar_anime.dart';
import '../common/user_avatar.dart';
import 'message_riche.dart';
import 'texte_repliable.dart';


/// L'avatar d'un agent au kit animé à côté de ses bulles, en tête-à-tête :
/// assez grand pour qu'on voie l'agent, quand les 32 points d'une personne
/// n'en montrent qu'une pastille (40 en 1.0.0+161 : trop peu pour se voir).
const tailleAvatarAgent = 56.0;
/// Bulle de message dans le chat (utilise les Events Matrix)
class MessageBubble extends ConsumerWidget {
  const MessageBubble({
    required this.event,
    required this.isMine,
    super.key,
    this.timeline,
    this.showAvatar = false,
    this.onTap,
    this.onLongPress,
    this.onReplyTap,
    this.onReagir,
    this.onLire,
    this.onDoubleTap,
    this.reactionsPermises = true,
    this.onBouton,
    this.reponseBouton,
    this.album,
    this.onOuvrirImage,
    this.highlighted = false,
    this.onReessayer,
    this.onSupprimerEnvoi,
  });

  final matrix.Event event;

  /// Timeline de la room, porteuse des agrégations (éditions, réactions).
  ///
  /// Sans elle la bulle affiche le message d'origine : les modifications
  /// ultérieures ne peuvent pas être résolues.
  final matrix.Timeline? timeline;

  /// Appui sur une réaction déjà posée : l'ajoute ou la retire.
  final void Function(String symbole)? onReagir;

  /// Lit le message à voix haute, ou arrête la lecture : null si le message
  /// n'a rien à lire (média).
  final VoidCallback? onLire;

  /// Double appui sur un message reçu : j'aime.
  final VoidCallback? onDoubleTap;

  /// Faux là où l'on ne peut pas écrire (canal officiel) : pas de pouces.
  final bool reactionsPermises;

  /// Appui sur un bouton proposé par un bot : renvoie sa valeur.
  /// Reçoit le **libellé** du bouton et sa **valeur** : le premier s'affiche
  /// dans la conversation, la seconde part à l'agent.
  final void Function(String texte, String valeur)? onBouton;

  /// Le libellé déjà choisi parmi ces boutons : ils laissent alors place à ce
  /// choix (voir `reponsesAuxBoutons`).
  final String? reponseBouton;

  /// Médias d'un même envoi, [event] compris, ou null s'il est seul.
  ///
  /// Quinze photos partagées ensemble remplissaient quinze bulles et toute la
  /// hauteur du fil ; elles tiennent ici dans une grille.
  final List<matrix.Event>? album;

  /// Appui sur une photo d'un [album] : ouvre la visionneuse sur elle. Sans
  /// lui, l'appui remonte à la bulle ([onTap]).
  final void Function(matrix.Event image)? onOuvrirImage;

  final bool isMine;
  final bool showAvatar;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onReplyTap;

  /// Sous un message à moi resté en échec : le relancer, ou le retirer.
  final VoidCallback? onReessayer;
  final VoidCallback? onSupprimerEnvoi;

  /// Message mis en évidence après un saut depuis la recherche : un fond
  /// temporaire aide à le repérer une fois replacé dans son contexte.
  final bool highlighted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // Style unique du corps d'un message, quel que soit le chemin de rendu.
    // Le texte brut prenait `bodyLarge` (15,5) tandis que le rendu riche
    // n'imposait rien et héritait de `bodyMedium` (14) : d'un message à
    // l'autre, la taille changeait selon qu'il portait ou non une mise en
    // forme, donc selon qu'il venait d'un agent ou d'une personne.
    final styleCorps = theme.textTheme.bodyLarge!.copyWith(
      fontSize:
          (theme.textTheme.bodyLarge!.fontSize ?? 15.5) *
          ref.watch(tailleTexteProvider).facteur,
    );
    final colorScheme = theme.colorScheme;
    final agent = _estUnAgent(ref);
    // Jamais un identifiant : le membre, sinon son profil, sinon un mot neutre.
    final nomExpediteur = isMine
        ? ''
        : event.nomLisibleDeLExpediteur ??
            ref.watch(nomContactProvider(event.senderId)) ??
            nomInconnu;

    // Contenu à rendre : le message d'origine avec ses éditions appliquées.
    // `event` reste la référence d'identité (eventId, horodatage, statut), car
    // c'est lui que visent la réponse, la suppression et le saut depuis la
    // recherche : une édition a son propre eventId, viser celui-ci casserait
    // ces actions.
    final timeline = this.timeline;
    final affiche = timeline == null ? event : event.getDisplayEvent(timeline);
    final modifie = timeline != null && event.aEteModifie(timeline);
    final lu = isMine && event.luParUnAutre;
    // La légende d'un album est posée sur la PREMIÈRE photo envoyée, alors
    // que la bulle est portée par la dernière arrivée : on la cherche dans
    // tout le groupe, sans quoi elle ne s'affichait jamais.
    final legende = [
      for (final media in album ?? [affiche]) media.legendePieceJointe,
    ].nonNulls.firstOrNull;

    return AnimatedContainer(
      duration: dureeAnimation(context, const Duration(milliseconds: 300)),
      color: highlighted
          ? colorScheme.primary.withValues(alpha: 0.18)
          : Colors.transparent,
      padding: const EdgeInsets.symmetric(
        horizontal: RempartTokens.espaceS,
        vertical: 3,
      ),
      // La rangée d'actions vit sous la rangée de la bulle, et non dans sa
      // colonne : l'avatar, aligné sur le bas, serait descendu à sa hauteur
      // au lieu de rester contre la bulle.
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: isMine
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // Avatar (pour les messages des autres)
              if (!isMine && showAvatar)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _buildSenderAvatar(context, agent: agent, nom: nomExpediteur),
                )
              else if (!isMine)
                SizedBox(width: _tailleAvatar(agent: agent) + 8),

              // Bulle de message, et sous elle ses réactions
              Flexible(
                child: Column(
                  crossAxisAlignment: isMine
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GestureDetector(
                      onTap: onTap,
                      onDoubleTap: onDoubleTap,
                      onLongPress: onLongPress,
                      child: Container(
                        constraints: BoxConstraints(
                          maxWidth: _largeurBulle(context),
                        ),
                        // Bulle « posée » : dégradé très léger sur les miennes, liseré
                        // et ombre courte sur celles des autres. Une couleur plate sur
                        // un fond plat donne l'impression d'un tableur.
                        decoration: BoxDecoration(
                          color: isMine ? null : colorScheme.surface,
                          gradient: isMine
                              ? LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    colorScheme.primary,
                                    Color.alphaBlend(
                                      Colors.black.withValues(alpha: 0.10),
                                      colorScheme.primary,
                                    ),
                                  ],
                                )
                              : null,
                          border: isMine
                              ? null
                              : Border.all(color: colorScheme.outlineVariant),
                          boxShadow: RempartTokens.ombreLegere(
                            theme.brightness,
                          ),
                          borderRadius: BorderRadius.only(
                            topLeft: const Radius.circular(
                              RempartTokens.rayonBulle,
                            ),
                            topRight: const Radius.circular(
                              RempartTokens.rayonBulle,
                            ),
                            bottomLeft: Radius.circular(
                              isMine ? RempartTokens.rayonBulle : 6,
                            ),
                            bottomRight: Radius.circular(
                              isMine ? 6 : RempartTokens.rayonBulle,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Réponse à un message
                            if (event.isReply) _buildReplyPreview(context),

                            // Contenu du message
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 9,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Dans un groupe, qui parle doit se lire sans
                                  // remonter à l'avatar : plusieurs voix se suivent.
                                  if (!isMine &&
                                      showAvatar &&
                                      !event.room.isDirectChat)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 2),
                                      child: Text(
                                        nomExpediteur,
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                              color: _couleurExpediteur(
                                                event.senderId,
                                                theme.brightness,
                                              ),
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                    ),
                                  // Pièces jointes (images, fichiers)
                                  if (affiche.isImageMessage ||
                                      affiche.isFileMessage ||
                                      affiche.isVideoMessage ||
                                      affiche.isAudioMessage)
                                    _buildAttachment(context, affiche),

                                  // Légende d'une pièce jointe : c'est un texte à
                                  // part entière, sous le fichier.
                                  if (legende != null)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 6),
                                      child: Text(
                                        legende,
                                        style: styleCorps.copyWith(
                                          color: isMine
                                              ? colorScheme.onPrimary
                                              : colorScheme.onSurface,
                                        ),
                                      ),
                                    ),

                                  // Texte du message. Un corps mis en forme
                                  // (`formatted_body`) passe par le rendu riche : sans
                                  // lui, un bloc de code d'agent arriverait aplati.
                                  // Sans légende, le corps d'un média est son nom de
                                  // fichier : rien à afficher pour une photo, une
                                  // vidéo, un vocal ou un fichier, dont la vignette
                                  // porte déjà le nom (il s'affichait deux fois).
                                  if (legende == null &&
                                      !affiche.isAudioMessage &&
                                      !affiche.isVideoMessage &&
                                      !affiche.isFileMessage &&
                                      (affiche.isTextMessage ||
                                          (affiche.plaintextBody.isNotEmpty &&
                                              !affiche.isImageMessage)))
                                    // Un code ou un mot de passe reste flouté jusqu'à
                                    // ce qu'on le demande : de quoi lire ses messages
                                    // en public sans livrer un secret au premier
                                    // regard par-dessus l'épaule. Le masque enveloppe
                                    // tout le corps, et non le seul jeton : « le mdp
                                    // du wifi est ... » en dit déjà trop.
                                    _PeutEtreMasque(
                                      masquer:
                                          !affiche.isDeleted &&
                                          ressembleAUnSecret(
                                            affiche.plaintextBody,
                                          ),
                                      surFondPropre: isMine,
                                      // Le rendu riche ne pose aucune taille et lit
                                      // celle qu'il hérite : c'est par ce style que
                                      // les deux chemins se rejoignent, et par lui que
                                      // le réglage de l'utilisateur les atteint tous
                                      // les deux.
                                      enfant: DefaultTextStyle.merge(
                                        style: styleCorps,
                                        child:
                                            affiche.corpsFormate != null &&
                                                !affiche.isDeleted
                                            ? MessageRiche(
                                                formattedBody:
                                                    affiche.corpsFormate!,
                                                couleurTexte: isMine
                                                    ? colorScheme.onPrimary
                                                    : colorScheme.onSurface,
                                                surFondPropre: isMine,
                                              )
                                            // `TexteAvecLiens` et non `Text` : un
                                            // message sans mise en forme contient lui
                                            // aussi des adresses, mortes jusqu'ici.
                                            : TexteAvecLiens(
                                                texte: affiche.displayText,
                                                surFondPropre: isMine,
                                                style: styleCorps.copyWith(
                                                  color: isMine
                                                      ? colorScheme.onPrimary
                                                      : colorScheme.onSurface,
                                                  fontStyle:
                                                      affiche.isDeleted ||
                                                          affiche
                                                              .isUnableToDecrypt
                                                      ? FontStyle.italic
                                                      : FontStyle.normal,
                                                ),
                                              ),
                                      ),
                                    ),

                                  const SizedBox(height: 4),

                                  // Heure et statut
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        DateFormat.Hm().format(
                                          event.originServerTs,
                                        ),
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              fontSize: 11,
                                              color: isMine
                                                  ? colorScheme.onPrimary
                                                        .withAlpha(190)
                                                  : colorScheme
                                                        .onSurfaceVariant,
                                            ),
                                      ),
                                      if (modifie) ...[
                                        const SizedBox(width: 4),
                                        Text(
                                          'modifié',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontStyle: FontStyle.italic,
                                            color: isMine
                                                ? colorScheme.onPrimary
                                                      .withAlpha(179)
                                                : colorScheme.onSurface
                                                      .withAlpha(128),
                                          ),
                                        ),
                                      ],
                                      if (isMine) ...[
                                        const SizedBox(width: 4),
                                        Icon(
                                          _iconeStatut(lu: lu),
                                          size: 14,
                                          color: _couleurStatut(
                                            colorScheme,
                                            lu: lu,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    _Boutons(
                      event: event,
                      onBouton: onBouton,
                      reponse: reponseBouton,
                    ),
                    _Reactions(
                      event: event,
                      timeline: timeline,
                      onReagir: onReagir,
                    ),
                    if (isMine)
                      _EtatEnvoi(
                        messages: album ?? [event],
                        onReessayer: onReessayer,
                        onSupprimer: onSupprimerEnvoi,
                      ),
                  ],
                ),
              ),

              // Espace pour les messages envoyés
              if (isMine) const SizedBox(width: 40),
            ],
          ),
          if (!isMine && !event.redacted)
            Padding(
              // Sous la bulle, pas sous l'avatar.
              padding: EdgeInsets.only(left: _tailleAvatar(agent: agent) + 8),
              child: _ActionsMessage(
                event: event,
                timeline: timeline,
                emojiJaime: ref.watch(emojiJaimeProvider),
                onLire: onLire,
                onReagir: reactionsPermises ? onReagir : null,
              ),
            ),
        ],
      ),
    );
  }

  /// Couleur du nom d'un participant, stable pour un même mxid.
  ///
  /// Reprend l'encre des avatars : le nom et la pastille de la même personne
  /// se répondent, ce qui aide à suivre une discussion à plusieurs. En sombre,
  /// une variante plus claire, sans quoi le nom se perdait dans la bulle.
  static Color _couleurExpediteur(String mxid, Brightness luminosite) =>
      RempartTokens.encreNom(mxid.hashCode.abs(), luminosite);

  /// Un agent au kit animé, en tête-à-tête : son avatar est plus grand, et
  /// s'ouvre en grand d'un appui. Seulement en tête-à-tête, où l'en-tête
  /// demande déjà le kit : dans un groupe, chaque membre coûterait une requête.
  bool _estUnAgent(WidgetRef ref) =>
      !isMine &&
      event.room.otherUserMxid == event.senderId &&
      ref.watch(kitAvatarProvider(event.senderId)).value != null;

  static double _tailleAvatar({required bool agent}) =>
      agent ? tailleAvatarAgent : 32;

  Widget _buildSenderAvatar(
    BuildContext context, {
    required bool agent,
    required String nom,
  }) {
    final avatar = UserAvatar(
      name: nom,
      mxc: event.senderAvatarUri,
      client: event.room.client,
      size: _tailleAvatar(agent: agent),
    );
    if (!agent) return avatar;
    return Semantics(
      button: true,
      label: "Voir l'avatar en grand",
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => ouvrirAvatarEnGrand(
            context,
            room: event.room,
            mxid: event.senderId,
          ),
          child: avatar,
        ),
      ),
    );
  }

  Widget _buildReplyPreview(BuildContext context) {
    final theme = Theme.of(context);
    final couleurs = CouleursCitation.pour(
      estLaMienne: isMine,
      schema: theme.colorScheme,
      luminosite: theme.brightness,
    );

    return FutureBuilder<matrix.Event?>(
      future: event.fetchReplyEvent(),
      builder: (context, snapshot) {
        final replyEvent = snapshot.data;

        return GestureDetector(
          onTap: onReplyTap,
          child: Container(
            margin: const EdgeInsets.only(left: 8, right: 8, top: 8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: couleurs.fond,
              borderRadius: BorderRadius.circular(8),
              border: Border(
                left: BorderSide(
                  color: couleurs.barre,
                  // Plus épaisse : c'est elle qui signale la citation d'un
                  // coup d'oeil, avant même la nuance de fond.
                  width: 4,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  // `nomLisibleDeLExpediteur` et non `senderDisplayName` :
                  // celui-ci retombe sur le localpart, donc affichait
                  // « u_fd8de5c7… » au-dessus de la citation tant que les
                  // membres n'étaient pas chargés.
                  replyEvent?.nomLisibleDeLExpediteur ?? 'Contact inconnu',
                  // Rien ne borne un display name Matrix, et celui-ci vient
                  // d'un tiers : sans troncature, un nom de 200 caractères
                  // étirait la citation sur toute la hauteur de l'écran.
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: couleurs.nom,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  replyEvent?.texteApercu ?? '...',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: couleurs.texte),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildAttachment(BuildContext context, matrix.Event affiche) {
    final fileInfo = affiche.fileInfo;

    final groupe = album;
    if (groupe != null && groupe.length > 1) {
      return _GrilleAlbum(evenements: groupe, onOuvrir: onOuvrirImage);
    }

    if (affiche.isImageMessage) {
      return _ImageJointe(event: affiche);
    }

    if (affiche.isVideoMessage) {
      return _VideoJointe(event: affiche);
    }

    if (affiche.isAudioMessage) {
      return _VocalJoint(event: affiche, isMine: isMine);
    }

    // Fichier générique
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.black.withAlpha(26),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _getFileIcon(fileInfo?.mimeType ?? ''),
            color: isMine
                ? Theme.of(context).colorScheme.onPrimary
                : Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  fileInfo?.fileName ?? 'Fichier',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w500,
                    color: isMine
                        ? Theme.of(context).colorScheme.onPrimary
                        : null,
                  ),
                ),
                if (fileInfo?.formattedSize.isNotEmpty ?? false)
                  Text(
                    fileInfo!.formattedSize,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: isMine
                          ? Colors.white70
                          : Theme.of(context).colorScheme.outline,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Statut d'un message envoyé.
  ///
  /// La double coche est réservée à la lecture effective par le destinataire.
  /// Elle était auparavant liée à `EventStatus.synced`, qui ne dit rien de
  /// plus que « le serveur a accepté le message » : tout message apparaissait
  /// donc comme lu à la seconde où il partait.
  IconData _iconeStatut({required bool lu}) {
    switch (event.status) {
      case matrix.EventStatus.error:
        return Icons.error_outline;
      case matrix.EventStatus.sending:
        return Icons.access_time;
      case matrix.EventStatus.sent:
      case matrix.EventStatus.synced:
        return lu ? Icons.done_all : Icons.done;
    }
  }

  Color _couleurStatut(ColorScheme colorScheme, {required bool lu}) {
    if (event.status == matrix.EventStatus.error) return Colors.red;
    return lu ? Colors.lightBlueAccent : colorScheme.onPrimary.withAlpha(179);
  }

  IconData _getFileIcon(String mimeType) {
    if (mimeType.startsWith('image/')) return Icons.image;
    if (mimeType.startsWith('video/')) return Icons.videocam;
    if (mimeType.startsWith('audio/')) return Icons.audiotrack;
    if (mimeType.contains('pdf')) return Icons.picture_as_pdf;
    if (mimeType.contains('word') || mimeType.contains('document')) {
      return Icons.description;
    }
    return Icons.insert_drive_file;
  }
}

/// Image d'un message, téléchargée ET déchiffrée.
///
/// Dans une room chiffrée, le média est chiffré côté serveur : son URL HTTP
/// brute ne renvoie que du chiffré, illisible par `Image.network` (vignette
/// bloquée sur son indicateur de chargement). On passe donc par
/// `chargerImage`, qui déchiffre et garde le résultat en mémoire.
class _ImageJointe extends StatefulWidget {
  const _ImageJointe({required this.event, this.enGrille = false, super.key});

  final matrix.Event event;

  /// Dans une mosaïque, l'image remplit sa case carrée au lieu de garder ses
  /// proportions : des photos de formats mêlés donneraient sinon une grille
  /// dentelée.
  final bool enGrille;

  @override
  State<_ImageJointe> createState() => _ImageJointeState();
}

class _ImageJointeState extends State<_ImageJointe> {
  MediaCharge? _media;
  bool _echec = false;

  @override
  void initState() {
    super.initState();
    _charger();
  }

  /// Un état de widget survit quand le fil se décale : une nouvelle photo
  /// arrivée en tête de liste redonne à chaque vignette l'événement de sa
  /// voisine. Charger une seule fois, à la création, laissait donc chaque
  /// vignette sur l'image d'avant, d'où la même photo répétée dans un album
  /// jusqu'à la réouverture de la conversation.
  @override
  void didUpdateWidget(_ImageJointe ancien) {
    super.didUpdateWidget(ancien);
    if (cleMedia(ancien.event) != cleMedia(widget.event)) {
      _echec = false;
      _charger();
    }
  }

  void _charger() {
    final cle = cleMedia(widget.event);
    // Déjà en mémoire : affichée dès la première image, sans indicateur.
    _media = CacheMedias.instance.deja(cle);
    if (_media != null) return;
    unawaited(
      chargerImage(widget.event).then(
        (media) {
          if (mounted && cleMedia(widget.event) == cle) {
            setState(() => _media = media);
          }
        },
        onError: (Object e) {
          debugPrint('MessageBubble: image non récupérée ($e)');
          if (mounted && cleMedia(widget.event) == cle) {
            setState(() => _echec = true);
          }
        },
      ),
    );
  }

  /// Proportions de la place réservée : celles de l'image dès qu'on les
  /// connaît, sinon celles qu'annonce le message. Réserver la bonne forme
  /// avant l'arrivée de l'image évite que le fil ne saute à chaque photo
  /// chargée. Bornées : un panorama deviendrait un fil, une capture d'écran
  /// une colonne.
  double _ratio() {
    final ratio = _media?.ratio ?? _ratioAnnonce(widget.event) ?? 4 / 3;
    return ratio.clamp(9 / 16, 1.91);
  }

  @override
  Widget build(BuildContext context) {
    final fond = Theme.of(context).colorScheme.surfaceContainerHighest;
    final media = _media;
    final Widget contenu;
    if (_echec) {
      contenu = ColoredBox(
        color: fond,
        child: const Center(child: Icon(Icons.broken_image, size: 48)),
      );
    } else if (media == null) {
      contenu = ColoredBox(
        color: fond,
        child: const Center(child: CircularProgressIndicator.adaptive()),
      );
    } else {
      contenu = Image.memory(
        media.octets,
        fit: BoxFit.cover,
        // Décodée à la taille où elle s'affiche, et non à celle du capteur :
        // une photo de 12 Mpx occupait environ 48 Mo en mémoire pour une
        // vignette de 280 points, et un fil chargé de photos faisait saccader
        // puis tomber un Android modeste. La largeur maximale d'une bulle
        // couvre aussi les cases d'un album, qui en font la moitié et se
        // recadrent au carré : le double de leur largeur tient jusqu'à un
        // format 2:1. La visionneuse, elle, garde la pleine résolution.
        cacheWidth:
            (_largeurBulle(context) * MediaQuery.devicePixelRatioOf(context))
                .round(),
        // Le décodage prend une image de retard : sans ce fond, la case
        // clignotait du gris au vide avant de montrer la photo.
        frameBuilder: (context, enfant, image, synchrone) =>
            image == null ? ColoredBox(color: fond) : enfant,
        errorBuilder: (context, error, stack) => ColoredBox(
          color: fond,
          child: const Center(child: Icon(Icons.broken_image, size: 48)),
        ),
      );
    }

    // En mosaïque, la case donne déjà la forme.
    if (widget.enGrille) return contenu;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: AspectRatio(aspectRatio: _ratio(), child: contenu),
    );
  }
}

/// Vidéo d'un message : sa vignette si l'expéditeur en a fourni une, sinon un
/// fond sombre, avec le bouton de lecture et la durée.
///
/// Elle s'affichait comme un fichier quelconque (icône, nom, taille) : pour la
/// regarder, il fallait l'enregistrer puis l'ouvrir ailleurs. L'appui, porté
/// par la bulle ou la case d'album, ouvre `LecteurVideo`.
class _VideoJointe extends StatefulWidget {
  const _VideoJointe({required this.event, this.enGrille = false, super.key});

  final matrix.Event event;
  final bool enGrille;

  @override
  State<_VideoJointe> createState() => _VideoJointeState();
}

class _VideoJointeState extends State<_VideoJointe> {
  MediaCharge? _vignette;

  @override
  void initState() {
    super.initState();
    _charger();
  }

  // Même raison que pour les images : l'état survit au décalage du fil. Et
  // chez l'expéditeur, la vidéo naît sans vignette (écho local) et ne la
  // reçoit qu'une fois l'envoi abouti : sans ce second cas, elle restait sur
  // son fond sombre jusqu'à la réouverture de la conversation.
  @override
  void didUpdateWidget(_VideoJointe ancien) {
    super.didUpdateWidget(ancien);
    if (cleMedia(ancien.event) != cleMedia(widget.event) ||
        ancien.event.hasThumbnail != widget.event.hasThumbnail) {
      _charger();
    }
  }

  void _charger() {
    _vignette = null;
    if (!widget.event.hasThumbnail) return;
    final cle = cleMedia(widget.event);
    _vignette = CacheMedias.instance.deja(cleVignette(widget.event));
    if (_vignette != null) return;
    unawaited(
      chargerVignette(widget.event).then(
        (vignette) {
          if (mounted && cleMedia(widget.event) == cle) {
            setState(() => _vignette = vignette);
          }
        },
        // Sans vignette, le fond sombre suffit : la vidéo reste lisible.
        onError: (Object e) => debugPrint('MessageBubble: vignette ($e)'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vignette = _vignette;
    final duree = widget.event.fileInfo?.formattedDuration ?? '';
    final contenu = Semantics(
      button: true,
      label: duree.isEmpty ? 'Vidéo' : 'Vidéo, $duree',
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (vignette != null)
            Image.memory(
              vignette.octets,
              fit: BoxFit.cover,
              cacheWidth:
                  (_largeurBulle(context) *
                          MediaQuery.devicePixelRatioOf(context))
                      .round(),
            )
          else
            const ColoredBox(color: Color(0xFF1B2433)),
          Center(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                color: Colors.black45,
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: EdgeInsets.all(widget.enGrille ? 6 : 10),
                child: Icon(
                  Icons.play_arrow,
                  color: Colors.white,
                  size: widget.enGrille ? 28 : 40,
                ),
              ),
            ),
          ),
          if (duree.isNotEmpty)
            Positioned(
              left: 8,
              bottom: 8,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Text(
                    duree,
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    if (widget.enGrille) return contenu;
    final ratio = vignette?.ratio ?? _ratioAnnonce(widget.event) ?? 16 / 9;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: AspectRatio(
        aspectRatio: ratio.clamp(9 / 16, 1.91),
        child: contenu,
      ),
    );
  }
}

/// Largeur sur hauteur annoncées par le message (`info.w` et `info.h`), si
/// l'expéditeur les a données.
double? _ratioAnnonce(matrix.Event event) {
  final info = event.content['info'];
  if (info is! Map) return null;
  final w = info['w'];
  final h = info['h'];
  if (w is! num || h is! num || w <= 0 || h <= 0) return null;
  return w / h;
}

/// Enveloppe un contenu d'un voile qui se lève au toucher.
///
/// Sans [masquer], le widget s'efface complètement : pas de `Stack` ni de
/// filtre inutile sur les bulles ordinaires, qui sont l'immense majorité.
class _PeutEtreMasque extends StatefulWidget {
  const _PeutEtreMasque({
    required this.masquer,
    required this.surFondPropre,
    required this.enfant,
  });

  final bool masquer;
  final bool surFondPropre;
  final Widget enfant;

  @override
  State<_PeutEtreMasque> createState() => _PeutEtreMasqueState();
}

class _PeutEtreMasqueState extends State<_PeutEtreMasque> {
  bool _revele = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.masquer || _revele) return widget.enfant;

    final theme = Theme.of(context);
    final couleur = widget.surFondPropre
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;

    return GestureDetector(
      onTap: () => setState(() => _revele = true),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Le contenu reste en place sous le voile : la bulle garde sa taille,
          // donc la liste ne saute pas au moment où on le révèle.
          ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 7, sigmaY: 7),
            child: Opacity(opacity: 0.55, child: widget.enfant),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.visibility_outlined, size: 15, color: couleur),
              const SizedBox(width: RempartTokens.espaceXs),
              Text(
                'Appuyer pour afficher',
                style: theme.textTheme.labelMedium?.copyWith(color: couleur),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Les réactions posées sous un message.
///
/// Un appui montre qui a réagi, et non une réaction de plus : dans un groupe,
/// on ne savait pas qui avait réagi à son message (relevé le 2026-10-02). On
/// réagit par l'appui long sur le message, comme pour toute réaction.
class _Reactions extends StatelessWidget {
  const _Reactions({
    required this.event,
    required this.timeline,
    required this.onReagir,
  });

  final matrix.Event event;
  final matrix.Timeline? timeline;
  final void Function(String symbole)? onReagir;

  @override
  Widget build(BuildContext context) {
    final fil = timeline;
    // Sans timeline, les agrégations ne sont pas résolues : mieux vaut ne rien
    // montrer qu'un décompte faux.
    if (fil == null) return const SizedBox.shrink();

    final moi = event.room.client.userID;
    final reactions = MatrixService.reactionsDe(event, fil, moi);
    if (reactions.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final reaction in reactions)
            InkWell(
              onTap: () => feuilleAdaptative<void>(
                context: context,
                showDragHandle: true,
                builder: (_) => _QuiAReagi(
                  reactions: reactions,
                  room: event.room,
                  onRetirer: onReagir,
                ),
              ),
              borderRadius: BorderRadius.circular(999),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: reaction.parMoi
                      ? theme.colorScheme.primary.withValues(alpha: 0.16)
                      : theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(999),
                  border: reaction.parMoi
                      ? Border.all(color: theme.colorScheme.primary)
                      : null,
                ),
                child: Text(
                  reaction.nombre > 1
                      ? '${reaction.symbole} ${reaction.nombre}'
                      : reaction.symbole,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Qui a réagi à un message, et avec quoi.
///
/// Ma réaction vient en tête, comme sur WhatsApp, et c'est d'ici qu'elle se
/// retire. Un nom se résout par le profil (`nomContactProvider`), jamais par
/// l'identifiant, qui ne dit rien à personne.
class _QuiAReagi extends ConsumerWidget {
  const _QuiAReagi({
    required this.reactions,
    required this.room,
    required this.onRetirer,
  });

  final List<ReactionGroupee> reactions;
  final matrix.Room room;
  final void Function(String symbole)? onRetirer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final moi = room.client.userID;
    final lignes = [
      for (final reaction in reactions)
        for (final mxid in reaction.expediteurs)
          (symbole: reaction.symbole, mxid: mxid),
    ]..sort((a, b) => (b.mxid == moi ? 1 : 0) - (a.mxid == moi ? 1 : 0));

    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            // Haut non nul : sur un grand écran, la feuille devient une
            // fenêtre sans poignée, et le titre touchait son bord.
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              lignes.length > 1 ? '${lignes.length} réactions' : '1 réaction',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          for (final ligne in lignes)
            _ligne(context, ref, ligne.symbole, ligne.mxid, ligne.mxid == moi),
        ],
      ),
    );
  }

  Widget _ligne(
    BuildContext context,
    WidgetRef ref,
    String symbole,
    String mxid,
    bool estMoi,
  ) {
    final nom = ref.watch(nomContactProvider(mxid)) ?? 'Contact inconnu';
    final retirer = estMoi ? onRetirer : null;
    return ListTile(
      leading: UserAvatar(
        name: nom,
        mxc: room
            .unsafeGetUserFromMemoryOrFallback(matrix.UserId(mxid))
            .avatarUrl,
        client: room.client,
        size: 40,
      ),
      title: Text(estMoi ? 'Vous' : nom),
      subtitle: retirer == null ? null : const Text('Appuyer pour retirer'),
      trailing: Text(symbole, style: const TextStyle(fontSize: 22)),
      onTap: retirer == null
          ? null
          : () {
              Navigator.pop(context);
              retirer(symbole);
            },
    );
  }
}

/// Les boutons que porte un message, lus dans `fr.rempart.boutons`.
///
/// Le champ vient d'un tiers : la passerelle borne ce qu'elle envoie (huit
/// boutons, libellés de 40 caractères, valeurs de 200), mais n'importe quel
/// client Matrix peut le poser tel qu'il veut. Mêmes bornes ici, sans quoi des
/// milliers de boutons gelaient l'écran de tout le salon ; et un bouton mal
/// formé (libellé qui n'est pas du texte) est ignoré plutôt que fatal.
List<({String texte, String valeur})> boutonsDuContenu(
  Map<String, dynamic> content,
) {
  final brut = content['fr.rempart.boutons'];
  if (brut is! List) return const [];
  final boutons = <({String texte, String valeur})>[];
  for (final item in brut) {
    if (boutons.length >= 8) break;
    if (item is! Map) continue;
    final texte = item['texte'];
    final valeur = item['valeur'];
    if (texte is! String || valeur is! String) continue;
    final t = texte.trim();
    final v = valeur.trim();
    if (t.isEmpty || v.isEmpty) continue;
    boutons.add((
      texte: t.length > 40 ? t.substring(0, 40) : t,
      valeur: v.length > 200 ? v.substring(0, 200) : v,
    ));
  }
  return boutons;
}

/// Boutons proposés par un bot sous son message.
///
/// Matrix n'a pas de standard pour cela : le champ `fr.rempart.boutons` est à
/// nous, et les autres clients l'ignorent. C'est pourquoi le texte du message
/// doit rester compréhensible sans eux, ce que la passerelle rappelle aux
/// agents : sur Element, la question doit rester répondable à la main.
class _Boutons extends StatelessWidget {
  const _Boutons({
    required this.event,
    required this.onBouton,
    required this.reponse,
  });

  final matrix.Event event;
  final void Function(String texte, String valeur)? onBouton;

  /// Le libellé que j'ai déjà choisi, ou `null` : la question est alors
  /// encore ouverte (voir `reponsesAuxBoutons`).
  final String? reponse;

  @override
  Widget build(BuildContext context) {
    // Un message effacé ne propose plus rien : ses boutons partiraient
    // répondre à une question qui n'existe plus.
    if (event.redacted || onBouton == null) return const SizedBox.shrink();

    final boutons = boutonsDuContenu(event.content);
    if (boutons.isEmpty) return const SizedBox.shrink();

    // Déjà répondu : les boutons laissent place au choix, en retrait. Sans
    // eux on ne risque plus d'y retoucher, et dans une suite de questions on
    // voit d'un coup d'oeil celles qui attendent encore.
    if (reponse case final choix?) {
      final theme = Theme.of(context);
      final couleur = theme.colorScheme.onSurfaceVariant;
      return Padding(
        padding: const EdgeInsets.only(top: 6, left: 4),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: _largeurBulle(context)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.check_rounded, size: 16, color: couleur),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  choix,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: couleur),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Deux par ligne, et le dernier seul prend toute la largeur : c'est la
    // forme d'un choix binaire coiffé d'un retrait (« Approuver / Toujours »,
    // puis « Annuler »), et elle se lit sans hésiter le pouce en l'air.
    final lignes = <List<({String texte, String valeur})>>[];
    for (var i = 0; i < boutons.length; i += 2) {
      lignes.add(boutons.sublist(i, math.min(i + 2, boutons.length)));
    }

    // Meme largeur maximale que la bulle : poses sous elle et non dedans, les
    // boutons s'etalaient sinon sur toute la fenetre, debordant visiblement du
    // message auquel ils repondent.
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: _largeurBulle(context)),
        child: Column(
          children: [
            for (final ligne in lignes)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    for (final bouton in ligne) ...[
                      Expanded(
                        child: _BoutonReponse(
                          texte: bouton.texte,
                          onTap: () => onBouton!(bouton.texte, bouton.valeur),
                        ),
                      ),
                      if (bouton != ligne.last) const SizedBox(width: 8),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Un bouton proposé sous un message d'agent.
///
/// Assez haut pour être touché sans viser (48 points, la cible minimale
/// recommandée), et teinté plutôt que cerné : sur le fond d'une bulle, une
/// simple bordure se perd, surtout en thème sombre.
/// Part de la largeur d'écran qu'occupe au plus une bulle, boutons compris.
const _partLargeurBulle = 0.78;

/// Largeur au-delà de laquelle une bulle cesse de s'élargir.
///
/// Une ligne de texte trop longue se lit mal : l'oeil perd le début de la
/// suivante. Sur un téléphone, c'est la part ci-dessus qui mord la première ;
/// sur un écran de bureau, où 78 % de la fenêtre font un pavé de deux mille
/// points de large, c'est ce plafond qui agit.
const _largeurMaxBulle = 560.0;

double _largeurBulle(BuildContext context) => math.min(
  MediaQuery.of(context).size.width * _partLargeurBulle,
  _largeurMaxBulle,
);

class _BoutonReponse extends StatelessWidget {
  const _BoutonReponse({required this.texte, required this.onTap});

  final String texte;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final couleur = theme.colorScheme.primary;

    return Material(
      color: couleur.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: couleur.withValues(alpha: 0.35)),
          ),
          child: Text(
            texte,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: theme.textTheme.labelLarge?.copyWith(
              color: couleur,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

/// Message vocal : un bouton, une barre de progression, une durée.
///
/// Le média est téléchargé ET déchiffré comme une image, puis lu depuis la
/// mémoire : dans une room chiffrée, l'URL brute ne rend que du chiffré, que le
/// lecteur refuserait sans rien expliquer.
///
/// Le téléchargement n'a lieu qu'au premier appui sur « lire », et non à
/// l'affichage : une conversation pleine de vocaux tirerait sinon plusieurs
/// mega-octets sans que personne ne les ait demandés.
class _VocalJoint extends ConsumerWidget {
  const _VocalJoint({required this.event, required this.isMine});

  final matrix.Event event;
  final bool isMine;

  /// Silhouette envoyée par l'expéditeur (MSC3246), entre 0 et 1024.
  ///
  /// Vide si le message vient d'un client qui n'en met pas : le dessin retombe
  /// alors sur une ligne régulière, plutôt que sur rien.
  List<int> get _formeOnde {
    final audio = event.content['org.matrix.msc1767.audio'];
    final brut = audio is Map ? audio['waveform'] : null;
    if (brut is! List) return const [];
    return [
      for (final v in brut)
        if (v is num) v.toInt().clamp(0, 1024),
    ];
  }

  /// Durée annoncée par l'expéditeur, en millisecondes (`info.duration`).
  ///
  /// Zéro si elle manque : un client tiers peut envoyer un audio sans elle. La
  /// barre reste alors à plat, mais la lecture fonctionne.
  Duration get _duree {
    final info = event.content['info'];
    final ms = info is Map ? info['duration'] : null;
    return ms is num ? Duration(milliseconds: ms.toInt()) : Duration.zero;
  }

  /// Se place dans le vocal, [fraction] valant 0 au début et 1 à la fin.
  ///
  /// Ne lance pas la lecture : on peut vouloir se placer avant d'écouter. Si
  /// le vocal joue déjà, il continue depuis le nouveau point.
  Future<void> _allerA(LecteurVocal lecteur, double fraction) async {
    final duree = _duree;
    // Sans durée annoncée (client tiers avare), l'abscisse ne veut rien dire :
    // on ne saurait pas où l'on va.
    if (duree == Duration.zero) return;
    await lecteur.allerA(event, duree * fraction.clamp(0.0, 1.0));
  }

  /// Passe au cran de vitesse suivant, pour ce vocal et tous les autres.
  void _vitesseSuivante(WidgetRef ref, LecteurVocal lecteur) {
    final suivante = vitesseSuivante(ref.read(vitesseVocalProvider));
    ref.read(vitesseVocalProvider.notifier).state = suivante;
    lecteur.changerVitesse(suivante);
  }

  static String _mmss(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lecteur = LecteurVocal.instance;
    final cle = cleMedia(event);
    // Lue ici et non dans le constructeur ci-dessous : Riverpod n'accepte
    // `watch` que pendant la construction de CE widget.
    final vitesse = ref.watch(vitesseVocalProvider);
    return ListenableBuilder(
      listenable: lecteur,
      builder: (context, _) => _dessiner(context, ref, lecteur, cle, vitesse),
    );
  }

  Widget _dessiner(
    BuildContext context,
    WidgetRef ref,
    LecteurVocal lecteur,
    String cle,
    double vitesse,
  ) {
    final theme = Theme.of(context);
    final position = lecteur.position(cle);
    final joue = lecteur.joue(cle);
    final chargement = lecteur.enChargement(cle);
    final couleur = isMine
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    final duree = _duree;
    final avancement = duree.inMilliseconds > 0
        ? (position.inMilliseconds / duree.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    final echec = lecteur.echec(cle);
    if (echec != null) {
      // Sur le web, la cause est presque toujours la meme et elle ne vient pas
      // de Rempart : le vocal est de l'AAC dans un M4A, format qu'un
      // navigateur sans codec proprietaire refuse de decoder. Opera sous
      // Linux, par exemple, rend « » a `canPlayType('audio/mp4')` la ou Chrome
      // rend « probably ». Dire « vocal illisible » ferait accuser le message,
      // qui est intact et s'ecoute ailleurs.
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.mic_off_outlined, color: couleur, size: 20),
          const SizedBox(width: 8),
          Flexible(
            child: Text(echec, style: TextStyle(color: couleur)),
          ),
        ],
      );
    }

    return SizedBox(
      width: 236,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Les trois commandes sur une ligne, centrées les unes sur les
          // autres : lecture, silhouette, vitesse. La durée est descendue
          // sous elles : une valeur qui se lit et ne se touche pas n'a
          // rien à faire dans cette rangée, et tant qu'elle y était, sa
          // hauteur poussait le bouton de lecture sous la silhouette.
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                onPressed: chargement
                    ? null
                    : () => unawaited(
                        lecteur.basculer(
                          event,
                          vitesse: ref.read(vitesseVocalProvider),
                        ),
                      ),
                // Sans elle, TalkBack et VoiceOver annonçaient « bouton », sans
                // dire s'il lance ou arrête, sur le geste central du vocal.
                tooltip: joue ? 'Pause' : 'Écouter le vocal',
                visualDensity: VisualDensity.compact,
                icon: chargement
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator.adaptive(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(couleur),
                        ),
                      )
                    : Icon(
                        joue ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        color: couleur,
                      ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // La silhouette fait office de barre de progression : on
                    // touche donc dedans pour se placer, à l'endroit même où l'on
                    // lit où l'on en est. Un appui seulement, pas un glissement :
                    // le glissement horizontal appartient déjà à la réponse
                    // rapide, et le lui prendre sur les vocaux ferait disparaître
                    // le geste sans prévenir.
                    Semantics(
                      // La silhouette sert de barre de progression : à
                      // l'oreille, elle ne disait rien. Elle annonce
                      // maintenant où l'on en est.
                      label: 'Progression du vocal',
                      value: '${_mmss(position)} sur ${_mmss(duree)}',
                      child: LayoutBuilder(
                        builder: (context, contraintes) => GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (details) => unawaited(
                            _allerA(
                              lecteur,
                              details.localPosition.dx / contraintes.maxWidth,
                            ),
                          ),
                          child: SizedBox(
                            height: 28,
                            width: double.infinity,
                            child: CustomPaint(
                              painter: _FormeOnde(
                                valeurs: _formeOnde,
                                avancement: avancement,
                                couleur: couleur,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _BoutonVitesse(
                vitesse: vitesse,
                couleur: couleur,
                onTap: () => _vitesseSuivante(ref, lecteur),
              ),
            ],
          ),
          // Sous la silhouette et non sous le bouton : c'est d'elle
          // qu'elle parle.
          Padding(
            padding: const EdgeInsets.only(left: 48),
            child: Text(
              position > Duration.zero
                  ? '${_mmss(position)} / ${_mmss(duree)}'
                  : _mmss(duree),
              style: theme.textTheme.bodySmall?.copyWith(color: couleur),
            ),
          ),
          _TranscriptionVocal(event: event, couleur: couleur),
        ],
      ),
    );
  }
}

/// La transcription d'un vocal, sous lui, une fois demandée (bouton « Tt »
/// de la rangée d'actions).
class _TranscriptionVocal extends StatelessWidget {
  const _TranscriptionVocal({required this.event, required this.couleur});

  final matrix.Event event;
  final Color couleur;

  @override
  Widget build(BuildContext context) {
    final service = TranscriptionVocale.instance;
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final etat = service.etat(event);
        if (etat == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final discret = theme.textTheme.bodySmall?.copyWith(color: couleur);
        final texte = etat.texte;
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: switch ((texte, etat.echec)) {
            (_, final String echec) => Text(echec, style: discret),
            (null, _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator.adaptive(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(couleur),
                  ),
                ),
                const SizedBox(width: 8),
                Text('Transcription...', style: discret),
              ],
            ),
            ('', _) => Text(
              'Aucune parole reconnue',
              style: discret?.copyWith(fontStyle: FontStyle.italic),
            ),
            (final String texte, _) => TexteRepliable(
              texte,
              // Repliée à chaque autre vocal : la liste du fil réutilise
              // ses éléments par position.
              key: ValueKey(cleMedia(event)),
              style: theme.textTheme.bodyMedium?.copyWith(color: couleur),
              styleLien: discret?.copyWith(
                color: couleur.withValues(alpha: 0.7),
                fontWeight: FontWeight.w600,
              ),
            ),
          },
        );
      },
    );
  }
}

/// Rangée d'actions sous un message reçu : lire à voix haute, transcrire un
/// vocal, j'aime ([emojiJaime], 👍 par défaut), pas d'accord (❌).
///
/// Les pouces sont des réactions ordinaires : un agent qui demande une
/// validation les reçoit comme s'ils avaient été choisis dans le menu.
/// Sous un message à moi qui n'est pas parti.
///
/// Tant qu'il attend, rien de plus que l'horloge de la bulle, sauf hors
/// ligne, où « En attente du réseau » dit qu'il partira tout seul. Refusé,
/// il dit « Non envoyé » et propose de le relancer ou de le retirer : avant,
/// il ne restait qu'une pastille rouge, et il fallait recopier le texte
/// (relevé par John le 2026-12-16).
class _EtatEnvoi extends ConsumerWidget {
  const _EtatEnvoi({
    required this.messages,
    required this.onReessayer,
    required this.onSupprimer,
  });

  /// Le message, ou les médias de son album.
  final List<matrix.Event> messages;
  final VoidCallback? onReessayer;
  final VoidCallback? onSupprimer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall;
    if (messages.any((m) => m.status.isError)) {
      final rouge = theme.colorScheme.error;
      return Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: RempartTokens.espaceXs,
        children: [
          Icon(Icons.error_outline, size: 16, color: rouge),
          Text('Non envoyé', style: style?.copyWith(color: rouge)),
          if (onReessayer != null)
            TextButton(onPressed: onReessayer, child: const Text('Réessayer')),
          if (onSupprimer != null)
            TextButton(onPressed: onSupprimer, child: const Text('Supprimer')),
        ],
      );
    }
    final enAttente =
        messages.any((m) => m.status.isSending) &&
        ref.watch(horsLigneProvider.select((v) => v.value ?? false));
    if (!enAttente) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: RempartTokens.espaceXs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.access_time,
            size: 14,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: RempartTokens.espaceXs),
          Text(
            'En attente du réseau',
            style: style?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _ActionsMessage extends StatelessWidget {
  const _ActionsMessage({
    required this.event,
    required this.timeline,
    required this.emojiJaime,
    required this.onLire,
    required this.onReagir,
  });

  final matrix.Event event;
  final matrix.Timeline? timeline;
  final String emojiJaime;
  final VoidCallback? onLire;
  final void Function(String symbole)? onReagir;

  @override
  Widget build(BuildContext context) {
    final couleur = Theme.of(context).colorScheme.onSurfaceVariant;
    final fil = timeline;
    final mes = fil == null
        ? const <String, String>{}
        : MatrixService.mesReactions(event, fil, event.room.client.userID);
    bool mienne(String symbole) => mes.containsValue(symbole);

    Widget bouton({
      required IconData icone,
      required String bulle,
      required VoidCallback onPressed,
    }) => IconButton(
      onPressed: onPressed,
      tooltip: bulle,
      icon: Icon(icone, size: 18),
      color: couleur,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 36, height: 32),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );

    final transcription = TranscriptionVocale.instance;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onLire != null)
            ValueListenableBuilder<String?>(
              valueListenable: LectureVoix.instance.enCours,
              builder: (context, enCours, _) => bouton(
                icone: enCours == event.eventId
                    ? Icons.pause_rounded
                    : Icons.volume_up_outlined,
                bulle: enCours == event.eventId
                    ? 'Arrêter la lecture'
                    : 'Lire à voix haute',
                onPressed: onLire!,
              ),
            ),
          if (event.isAudioMessage)
            FutureBuilder<bool>(
              future: transcription.disponible(),
              builder: (context, disponible) => disponible.data ?? false
                  ? bouton(
                      icone: Icons.text_fields_rounded,
                      bulle: 'Transcrire',
                      onPressed: () =>
                          unawaited(transcription.transcrire(event)),
                    )
                  : const SizedBox.shrink(),
            ),
          if (onReagir != null) ...[
            bouton(
              icone: mienne(emojiJaime)
                  ? Icons.thumb_up_rounded
                  : Icons.thumb_up_outlined,
              bulle: "J'aime",
              onPressed: () => onReagir!(emojiJaime),
            ),
            bouton(
              icone: mienne('❌')
                  ? Icons.thumb_down_rounded
                  : Icons.thumb_down_outlined,
              bulle: "Je n'aime pas",
              onPressed: () => onReagir!('❌'),
            ),
          ],
        ],
      ),
    );
  }
}

/// Le cran de vitesse, en bout de bulle.
///
/// Sur la même ligne que la lecture et la silhouette : les trois commandes du
/// vocal se tiennent alors d'un bord à l'autre, au lieu d'en reléguer une sous
/// la durée, où elle passait pour une annotation.
///
/// Discret tant qu'on n'y touche pas : un vocal s'écoute d'abord, la vitesse
/// n'est qu'un recours. D'où une pastille teintée plutôt qu'un bouton, assez
/// large cependant pour être touchée sans viser.
class _BoutonVitesse extends StatelessWidget {
  const _BoutonVitesse({
    required this.vitesse,
    required this.couleur,
    required this.onTap,
  });

  final double vitesse;
  final Color couleur;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // Lue seule, la pastille disait « x1 » : un nombre sans objet.
    return Semantics(
      button: true,
      label: 'Vitesse de lecture',
      value: libelleVitesseVocal(vitesse),
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: couleur.withValues(alpha: vitesse == 1 ? 0.12 : 0.24),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Text(
                libelleVitesseVocal(vitesse),
                style: Theme.of(context).textTheme.labelSmall
                    ?.copyWith(color: couleur, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Silhouette du son, façon barres verticales.
///
/// Le dessin est fait ici et non par un paquet : c'est une trentaine de lignes,
/// contre une dépendance de plus à suivre pour un rectangle par barre.
///
/// Les barres déjà écoutées sont pleines, les autres estompées : c'est ce qui
/// tient lieu de barre de progression, sans en ajouter une seconde.
class _FormeOnde extends CustomPainter {
  const _FormeOnde({
    required this.valeurs,
    required this.avancement,
    required this.couleur,
  });

  /// Amplitudes entre 0 et 1024. Vide, on dessine une ligne régulière : un
  /// vocal venu d'un autre client reste ainsi lisible et cliquable.
  final List<int> valeurs;
  final double avancement;
  final Color couleur;

  static const _largeurBarre = 3.0;
  static const _espace = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final pas = _largeurBarre + _espace;
    final nombre = (size.width / pas).floor().clamp(1, 200);
    final peintre = Paint()..strokeCap = StrokeCap.round;
    final milieu = size.height / 2;

    for (var i = 0; i < nombre; i++) {
      // Rééchantillonnage à la volée : la silhouette reçue n'a aucune raison
      // de compter exactement le nombre de barres qui tiennent à l'écran.
      final valeur = valeurs.isEmpty
          ? 0.35
          : valeurs[(i * valeurs.length / nombre).floor().clamp(
                  0,
                  valeurs.length - 1,
                )] /
                1024;
      // Un minimum visible : une barre de hauteur nulle ferait un trou dans la
      // silhouette, qu'on lirait comme un défaut d'affichage.
      final hauteur = (valeur * size.height).clamp(3.0, size.height);
      final x = i * pas + _largeurBarre / 2;
      peintre
        ..color = (i / nombre) <= avancement
            ? couleur
            : couleur.withValues(alpha: 0.35)
        ..strokeWidth = _largeurBarre;
      canvas.drawLine(
        Offset(x, milieu - hauteur / 2),
        Offset(x, milieu + hauteur / 2),
        peintre,
      );
    }
  }

  @override
  bool shouldRepaint(_FormeOnde ancien) =>
      ancien.avancement != avancement ||
      ancien.couleur != couleur ||
      ancien.valeurs != valeurs;
}

/// Les médias d'un même envoi, en mosaïque.
///
/// Deux par ligne, quatre cases au plus, le nombre des autres posé sur la
/// dernière : au-delà, une photo de téléphone devient une vignette qu'on ne
/// reconnaît plus, et vingt photos en mosaïque ne se regardent pas, elles se
/// parcourent (dans la visionneuse). Pour un nombre impair, la dernière prend
/// toute la largeur, en bandeau, ce qui évite un trou à droite.
class _GrilleAlbum extends StatelessWidget {
  const _GrilleAlbum({required this.evenements, this.onOuvrir});

  /// Du plus récent au plus ancien, dans l'ordre du fil.
  final List<matrix.Event> evenements;

  final void Function(matrix.Event image)? onOuvrir;

  static const _maxVisibles = 4;

  @override
  Widget build(BuildContext context) {
    // Dans l'ordre de l'envoi : la première photo choisie en haut à gauche.
    final ordre = evenements.reversed.toList();
    final visibles = ordre.take(_maxVisibles).toList();
    final restants = ordre.length - visibles.length;

    final lignes = <List<matrix.Event>>[];
    for (var i = 0; i < visibles.length; i += 2) {
      lignes.add(visibles.sublist(i, math.min(i + 2, visibles.length)));
    }

    return SizedBox(
      width: 240,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final ligne in lignes)
            Padding(
              padding: EdgeInsets.only(bottom: ligne == lignes.last ? 0 : 3),
              child: Row(
                children: [
                  for (final evenement in ligne) ...[
                    Expanded(
                      child: AspectRatio(
                        aspectRatio: ligne.length == 1 ? 2 : 1,
                        child: GestureDetector(
                          onTap: onOuvrir == null
                              ? null
                              : () => onOuvrir!(evenement),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                // Une clé par média : sans elle, une photo
                                // arrivée en cours de route redistribuait les
                                // vignettes entre les cases.
                                if (evenement.isVideoMessage)
                                  _VideoJointe(
                                    key: ValueKey(cleMedia(evenement)),
                                    event: evenement,
                                    enGrille: true,
                                  )
                                else
                                  _ImageJointe(
                                    key: ValueKey(cleMedia(evenement)),
                                    event: evenement,
                                    enGrille: true,
                                  ),
                                if (restants > 0 && evenement == visibles.last)
                                  ColoredBox(
                                    color: Colors.black.withValues(alpha: 0.55),
                                    child: Center(
                                      child: Text(
                                        '+$restants',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 24,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (evenement != ligne.last) const SizedBox(width: 3),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
