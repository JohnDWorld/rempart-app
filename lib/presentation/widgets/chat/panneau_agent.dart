import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart' as matrix;

import '../../../app/theme.dart';
import '../../../core/mouvement.dart';
import '../../../core/utils/avatar_anime.dart';
import '../common/avatar_anime.dart';

/// Le haut d'une conversation avec un agent au kit animé : son avatar rond, en
/// grand, qui joue ce qu'il fait (repos, réfléchit, travaille, parle), son nom
/// dans une pastille qui le chevauche, et dessous, ce qu'il fait (« Réfléchit… »,
/// « Travaille… »).
///
/// Ce que l'agent dit faire (`fr.rempart.activite`, ATELIER-35) choisit la
/// boucle, et son libellé (« 🔎 Cherche sur le web ») prend la place de la
/// ligne d'état, d'où la pastille qui s'élargit et un texte coupé s'il est trop
/// long. Sans signal vivant, la boucle se déduit de mon message, de sa saisie
/// et de sa réponse (`boucleAvatar`).
class PanneauAgent extends ConsumerStatefulWidget {
  const PanneauAgent({
    required this.room,
    required this.mxid,
    required this.nom,
    required this.taille,
    required this.pastille,
    required this.onTapNom,
    super.key,
  });

  final matrix.Room room;
  final String mxid;
  final String nom;

  /// Diamètre de l'avatar.
  final double taille;

  /// Le dessin des pastilles de l'en-tête, pour que celle du nom leur
  /// ressemble.
  final Widget Function(Widget enfant) pastille;

  /// Toucher le nom ouvre la fiche du contact, comme dans la pastille repliée.
  final VoidCallback onTapNom;

  /// La pastille du nom remonte d'autant sur le bas de l'avatar.
  static const recouvrement = 14.0;

  /// La hauteur à réserver sous l'avatar, ligne d'état comprise, pour que rien
  /// ne bouge quand elle paraît.
  static double hauteur(double taille) => taille - recouvrement + 52;

  /// Le diamètre de l'avatar sur un écran de taille [ecran] : un dixième de sa
  /// hauteur, entre 64 et 96 points, et jamais plus que la place laissée entre
  /// le bouton retour et les deux boutons de droite (de chaque côté : la
  /// marge, deux boutons ronds de 48 points et leur écart).
  ///
  /// À mi-chemin de l'avatar de 44 points de la pastille (1.0.0+161) et des
  /// 140 points de la 164, que John a trouvés « un chouille trop grands »
  /// (REMPART-54) : 94 points sur son téléphone.
  static double tailleAvatar(Size ecran, {double largeurMax = double.infinity}) {
    final place = math.min(ecran.width, largeurMax) - 2 * 120;
    return math.min((ecran.height * 0.10).clamp(64.0, 96.0), place);
  }

  @override
  ConsumerState<PanneauAgent> createState() => _PanneauAgentState();
}

class _PanneauAgentState extends ConsumerState<PanneauAgent> with SuiviBoucle {
  @override
  matrix.Room get salonSuivi => widget.room;

  @override
  String get compteSuivi => widget.mxid;

  @override
  Widget build(BuildContext context) {
    final boucle = boucleDuMoment();
    final libelle = activiteSuivie()?.libelle ?? '';
    final theme = Theme.of(context);
    final couleurs = theme.colorScheme;
    final taille = widget.taille;
    // Le libellé de l'agent se suffit (il porte souvent son emoji, « 🔎
    // Cherche sur le web ») : l'icône ne double que l'état seul.
    final etat = libelle.isNotEmpty && boucle != BoucleAvatar.repos
        ? (null, libelle)
        : switch (boucle) {
            BoucleAvatar.reflechit => (Icons.psychology_outlined, 'Réfléchit…'),
            BoucleAvatar.travaille => (Icons.handyman_outlined, 'Travaille…'),
            _ => null,
          };

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: couleurs.outlineVariant),
            boxShadow: RempartTokens.ombreLegere(theme.brightness),
          ),
          // Les images en pleine définition, les vignettes agrandies d'ici là
          // (comme la grande vue). Un appui ouvre celle-ci.
          child: AvatarAnime(
            room: widget.room,
            mxid: widget.mxid,
            size: taille,
            original: true,
            agrandir: true,
            forcer: boucle,
            repli: AvatarAnime(
              room: widget.room,
              mxid: widget.mxid,
              size: taille,
              agrandir: true,
              forcer: boucle,
              repli: SizedBox.square(dimension: taille),
            ),
          ),
        ),
        Transform.translate(
          offset: const Offset(0, -PanneauAgent.recouvrement),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTapNom,
            child: widget.pastille(
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: AnimatedSize(
                  duration: dureeAnimation(
                    context,
                    const Duration(milliseconds: 200),
                  ),
                  alignment: Alignment.topCenter,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.nom,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (etat != null)
                        Semantics(
                          liveRegion: true,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (etat.$1 case final icone?) ...[
                                Icon(icone, size: 15, color: couleurs.primary),
                                const SizedBox(width: 4),
                              ],
                              Flexible(
                                child: Text(
                                  etat.$2,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: couleurs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
