import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart' as matrix;

import '../../../app/theme.dart';
import '../../../core/mouvement.dart';
import '../../../core/utils/activite.dart';
import '../../../core/utils/avatar_anime.dart';
import '../../../data/providers/providers.dart';

/// L'avatar d'un compte qui a un kit d'images (les bots de l'Atelier) : il
/// respire au repos, réfléchit, travaille et parle selon ce qu'il fait dans
/// [room] (voir `boucleAvatar`). Sans kit, [repli], l'avatar fixe habituel.
///
/// Les boucles sont montées ici, à partir des images du kit, sans vidéo : les
/// images d'un kit ne se superposent pas au pixel près (le visage est
/// redessiné à chaque fois), d'où des fondus plutôt que des changements secs.
/// Mouvement réduit demandé au système : l'image de chaque état, immobile.
class AvatarAnime extends ConsumerStatefulWidget {
  const AvatarAnime({
    required this.room,
    required this.mxid,
    required this.repli,
    this.size = 36,
    this.agrandir = false,
    this.original = false,
    this.forcer,
    super.key,
  });

  final matrix.Room room;
  final String mxid;
  final Widget repli;
  final double size;

  /// Un appui ouvre la grande vue de l'avatar (seulement s'il a un kit).
  final bool agrandir;

  /// Les images en pleine définition plutôt que les vignettes : la grande vue.
  final bool original;

  /// Joue cette boucle au lieu de celle que dicte la conversation.
  final BoucleAvatar? forcer;

  @override
  ConsumerState<AvatarAnime> createState() => _AvatarAnimeState();
}

class _AvatarAnimeState extends ConsumerState<AvatarAnime>
    with SingleTickerProviderStateMixin, SuiviBoucle {
  /// Un cycle commun à toutes les boucles ; chaque période en est un diviseur,
  /// pour qu'aucune ne saute au bouclage.
  static const _cycleMs = 4000.0;
  late final _horloge = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: _cycleMs.toInt()),
  );

  Map<String, Uri>? _precharge;

  @override
  matrix.Room get salonSuivi => widget.room;

  @override
  String get compteSuivi => widget.mxid;

  @override
  void dispose() {
    _horloge.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final kit = ref
        .watch(
          (widget.original ? kitAvatarOriginalProvider : kitAvatarProvider)(
            widget.mxid,
          ),
        )
        .value;
    final reduit = animationsReduites(context);
    // Ne tourner que s'il y a quelque chose à animer : un contrôleur qui tourne
    // redessine à chaque image, même sans rien à l'écran.
    final tourner = kit != null && !reduit;
    if (tourner != _horloge.isAnimating) {
      tourner ? _horloge.repeat() : _horloge.stop();
    }
    if (kit == null) return widget.repli;

    final images = _images(kit);
    _prechargerUneFois(kit, images);
    final etat = widget.forcer ?? boucleDuMoment();
    final video = reduit ? null : images[bouclesVideoKit[etat]];

    final avatar = SizedBox.square(
      dimension: widget.size,
      child: AnimatedSwitcher(
        duration: dureeAnimation(context, const Duration(milliseconds: 220)),
        // Seule la nouvelle boucle apparaît en fondu, par-dessus l'ancienne
        // restée opaque : si les deux s'effacent l'une dans l'autre, l'avatar
        // pâlit à mi-chemin et le fond transparaît (vu sur l'émulateur).
        transitionBuilder: (enfant, animation) => enfant.key == ValueKey(etat)
            ? FadeTransition(opacity: animation, child: enfant)
            : enfant,
        child: KeyedSubtree(
          key: ValueKey(etat),
          // La boucle vidéo du kit si l'Atelier l'a fournie : elle se joue
          // seule, comme une image animée.
          child: video != null
              ? _Rond(image: video, taille: widget.size)
              : AnimatedBuilder(
                  animation: _horloge,
                  builder: (context, _) => _boucle(
                    etat,
                    (cle) => images[cle] ?? images['neutre']!,
                    reduit ? 0 : _horloge.value * _cycleMs,
                    reduit: reduit,
                  ),
                ),
        ),
      ),
    );
    if (!widget.agrandir) return avatar;
    return Semantics(
      button: true,
      label: "Voir l'avatar en grand",
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => ouvrirAvatarEnGrand(
            context,
            room: widget.room,
            mxid: widget.mxid,
          ),
          child: avatar,
        ),
      ),
    );
  }

  Map<String, ImageProvider> _images(Map<String, Uri> kit) => {
    for (final MapEntry(:key, :value) in kit.entries)
      key: imageMedia(value, widget.room.client),
  };

  /// Toutes les images chargées d'avance : sinon, la première bascule vers
  /// « parle » ou « travail » montrerait un rond vide le temps du téléchargement.
  void _prechargerUneFois(
    Map<String, Uri> kit,
    Map<String, ImageProvider> images,
  ) {
    if (_precharge == kit) return;
    _precharge = kit;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final image in images.values) {
        unawaited(precacheImage(image, context));
      }
    });
  }

  Widget _boucle(
    BoucleAvatar boucle,
    ImageProvider Function(String) image,
    double t, {
    required bool reduit,
  }) {
    final taille = widget.size;
    double onde(double periodeMs) => math.sin(2 * math.pi * t / periodeMs);

    switch (boucle) {
      case BoucleAvatar.repos:
        // Respiration lente : quatre secondes, à peine plus grand.
        return Transform.scale(
          scale: 1 + 0.025 * onde(_cycleMs),
          child: _Rond(image: image('neutre'), taille: taille),
        );
      case BoucleAvatar.reflechit:
        return Stack(
          children: [
            Transform.scale(
              scale: 1 + 0.015 * onde(_cycleMs),
              child: _Rond(image: image('reflechit'), taille: taille),
            ),
            Positioned(
              top: 0,
              right: 0,
              // Un point de plus allumé toutes les 444 ms (9 par cycle).
              child: _Points(
                taille: taille,
                allume: reduit ? null : (t * 9 ~/ _cycleMs) % 3,
              ),
            ),
          ],
        );
      case BoucleAvatar.travaille:
        // Petits sauts rapides, comme les mains qui tapent (10 par cycle).
        return Transform.translate(
          offset: Offset(0, -taille * 0.035 * onde(_cycleMs / 10).abs()),
          child: _Rond(image: image('travail'), taille: taille),
        );
      case BoucleAvatar.parle:
        // Bouche fermée, fondu, bouche ouverte, fondu : 500 ms le tour.
        return Stack(
          children: [
            _Rond(image: image('neutre'), taille: taille),
            Opacity(
              opacity: reduit ? 0 : _trapeze((t % 500) / 500),
              child: _Rond(image: image('parle'), taille: taille),
            ),
          ],
        );
    }
  }

  /// 0 puis 1 puis 0 sur un tour, avec des fondus de 30 % chacun et des
  /// paliers entre eux : l'image reste assez pour se lire.
  static double _trapeze(double p) {
    if (p < 0.3) return p / 0.3;
    if (p < 0.5) return 1;
    if (p < 0.8) return 1 - (p - 0.5) / 0.3;
    return 0;
  }
}

/// Suit ce que fait [compteSuivi] dans [salonSuivi] pour choisir sa boucle
/// (voir `boucleAvatar`) : l'avatar animé, et la bulle qui le montre au
/// travail sous le dernier message.
mixin SuiviBoucle<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  matrix.Room get salonSuivi;
  String get compteSuivi;

  Timer? _revoir;
  DateTime? _ecritDepuis;
  String? _dernierId;
  DateTime? _dernierVu;

  @override
  void dispose() {
    _revoir?.cancel();
    super.dispose();
  }

  /// La boucle du moment, et un rendez-vous pour la reposer quand le temps
  /// seul la fera changer (« réfléchit » qui devient « travaille »).
  BoucleAvatar boucleDuMoment() {
    // Un nouveau message passe par le sync, la saisie aussi.
    ref.watch(syncTickProvider);
    final ecrit =
        (ref.watch(typingUsersProvider(salonSuivi.id)).value ??
                const <String>[])
            .contains(compteSuivi);
    final maintenant = DateTime.now();
    _ecritDepuis = ecrit ? (_ecritDepuis ?? maintenant) : null;

    final dernier = salonSuivi.lastEvent;
    if (dernier?.eventId != _dernierId) {
      _dernierId = dernier?.eventId;
      // L'heure du serveur, sauf si elle est en avance sur la nôtre : prise
      // telle quelle, elle le ferait parler jusqu'à ce que l'horloge la
      // rattrape.
      final ts = dernier?.originServerTs;
      _dernierVu = ts == null || ts.isAfter(maintenant) ? maintenant : ts;
    }

    final r = boucleAvatar(
      maintenant: maintenant,
      ecritDepuis: _ecritDepuis,
      dernierMessage: dernier == null ? null : _dernierVu,
      dernierEstDeLui: dernier?.senderId == compteSuivi,
    );
    _revoir?.cancel();
    final revoir = r.revoir;
    if (revoir != null) {
      _revoir = Timer(revoir, () {
        if (mounted) setState(() {});
      });
    }
    // Ce que l'agent dit faire passe avant ce qu'on en devine.
    return activiteSuivie()?.etat ?? r.boucle;
  }

  /// Ce que l'agent dit faire en ce moment (`fr.rempart.activite`), ou `null`.
  ActiviteAgent? activiteSuivie() =>
      ref.watch(activiteAgentsProvider(salonSuivi.id)).value?[compteSuivi];
}

class _Rond extends StatelessWidget {
  const _Rond({required this.image, required this.taille});

  final ImageProvider image;
  final double taille;

  @override
  Widget build(BuildContext context) => ClipOval(
    child: Image(
      image: image,
      width: taille,
      height: taille,
      fit: BoxFit.cover,
      // Garde l'image précédente pendant qu'une autre se charge, au lieu
      // d'un rond vide.
      gaplessPlayback: true,
    ),
  );
}

/// Trois petits points dans une pastille, [allume] le point en avant (aucun
/// quand les animations sont réduites : les trois à moitié).
class _Points extends StatelessWidget {
  const _Points({required this.taille, required this.allume});

  final double taille;
  final int? allume;

  @override
  Widget build(BuildContext context) {
    final couleurs = Theme.of(context).colorScheme;
    final point = (taille * 0.1).clamp(3.0, 16.0);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: point * 0.6,
        vertical: point * 0.5,
      ),
      decoration: BoxDecoration(
        color: couleurs.surface,
        borderRadius: BorderRadius.circular(point),
        border: Border.all(color: couleurs.outlineVariant, width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Container(
              width: point,
              height: point,
              margin: EdgeInsets.only(left: i == 0 ? 0 : point * 0.4),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: couleurs.primary.withValues(
                  alpha: i == allume ? 1 : 0.35,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// La grande vue d'un avatar animé : il joue ce que fait l'agent, et chaque
/// boucle peut se regarder à part (sinon « parle » ne se voit qu'à l'arrivée
/// d'une réponse).
Future<void> ouvrirAvatarEnGrand(
  BuildContext context, {
  required matrix.Room room,
  required String mxid,
}) => showDialog<void>(
  context: context,
  builder: (_) => _GrandeVue(room: room, mxid: mxid),
);

class _GrandeVue extends ConsumerStatefulWidget {
  const _GrandeVue({required this.room, required this.mxid});

  final matrix.Room room;
  final String mxid;

  @override
  ConsumerState<_GrandeVue> createState() => _GrandeVueState();
}

class _GrandeVueState extends ConsumerState<_GrandeVue> {
  static const _choix = [
    ('En direct', null),
    ('Repos', BoucleAvatar.repos),
    ('Réfléchit', BoucleAvatar.reflechit),
    ('Travaille', BoucleAvatar.travaille),
    ('Parle', BoucleAvatar.parle),
  ];

  BoucleAvatar? _forcer;

  @override
  Widget build(BuildContext context) {
    final nom = ref.watch(nomContactProvider(widget.mxid));
    final hauteur = MediaQuery.sizeOf(context).height;
    return Dialog(
      insetPadding: const EdgeInsets.all(RempartTokens.espaceL),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(RempartTokens.espaceXl),
        child: LayoutBuilder(
          builder: (context, contraintes) {
            // Assez grand pour lire l'expression, sans pousser les choix hors
            // de l'écran d'un téléphone couché.
            final cote = [
              contraintes.maxWidth,
              320.0,
              hauteur * 0.45,
            ].reduce(math.min);
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  image: true,
                  label: nom == null ? 'Avatar animé' : 'Avatar animé de $nom',
                  child: ExcludeSemantics(
                    // Les vignettes d'abord, agrandies, le temps que les
                    // images en pleine définition arrivent.
                    child: AvatarAnime(
                      room: widget.room,
                      mxid: widget.mxid,
                      size: cote,
                      original: true,
                      forcer: _forcer,
                      repli: AvatarAnime(
                        room: widget.room,
                        mxid: widget.mxid,
                        size: cote,
                        forcer: _forcer,
                        repli: SizedBox.square(dimension: cote),
                      ),
                    ),
                  ),
                ),
                if (nom != null) ...[
                  const SizedBox(height: RempartTokens.espaceL),
                  Text(
                    nom,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ],
                const SizedBox(height: RempartTokens.espaceL),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: RempartTokens.espaceS,
                  runSpacing: RempartTokens.espaceS,
                  children: [
                    for (final (libelle, boucle) in _choix)
                      ChoiceChip(
                        label: Text(libelle),
                        selected: _forcer == boucle,
                        onSelected: (_) => setState(() => _forcer = boucle),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
