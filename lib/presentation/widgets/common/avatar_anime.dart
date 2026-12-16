import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:matrix/matrix.dart' as matrix;

import '../../../core/mouvement.dart';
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
    super.key,
  });

  final matrix.Room room;
  final String mxid;
  final Widget repli;
  final double size;

  @override
  ConsumerState<AvatarAnime> createState() => _AvatarAnimeState();
}

class _AvatarAnimeState extends ConsumerState<AvatarAnime>
    with SingleTickerProviderStateMixin {
  /// Un cycle commun à toutes les boucles ; chaque période en est un diviseur,
  /// pour qu'aucune ne saute au bouclage.
  static const _cycleMs = 4000.0;
  late final _horloge = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: _cycleMs.toInt()),
  );

  Timer? _revoir;
  DateTime? _ecritDepuis;
  String? _dernierId;
  DateTime? _dernierVu;
  Map<String, Uri>? _precharge;

  @override
  void dispose() {
    _revoir?.cancel();
    _horloge.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final kit = ref.watch(kitAvatarProvider(widget.mxid)).value;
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
    final etat = _etat();

    return SizedBox.square(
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
          child: AnimatedBuilder(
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
  }

  /// La boucle du moment, et un rendez-vous pour la reposer quand le temps
  /// seul la fera changer (« réfléchit » qui devient « travaille »).
  BoucleAvatar _etat() {
    // Un nouveau message passe par le sync, la saisie aussi.
    ref.watch(syncTickProvider);
    final ecrit = (ref.watch(typingUsersProvider(widget.room.id)).value ??
            const <String>[])
        .contains(widget.mxid);
    final maintenant = DateTime.now();
    _ecritDepuis = ecrit ? (_ecritDepuis ?? maintenant) : null;

    final dernier = widget.room.lastEvent;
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
      dernierEstDeLui: dernier?.senderId == widget.mxid,
    );
    _revoir?.cancel();
    final revoir = r.revoir;
    if (revoir != null) {
      _revoir = Timer(revoir, () {
        if (mounted) setState(() {});
      });
    }
    return r.boucle;
  }

  Map<String, ImageProvider> _images(Map<String, Uri> kit) {
    // Médias authentifiés depuis Matrix 1.11 : sans jeton, refusés (même
    // raison que dans `UserAvatar`).
    final jeton = widget.room.client.accessToken;
    final entetes = jeton == null ? null : {'Authorization': 'Bearer $jeton'};
    return {
      for (final MapEntry(:key, :value) in kit.entries)
        key: NetworkImage(value.toString(), headers: entetes),
    };
  }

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
    final point = (taille * 0.1).clamp(3.0, 8.0);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: point * 0.6, vertical: point * 0.5),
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
                color: couleurs.primary
                    .withValues(alpha: i == allume ? 1 : 0.35),
              ),
            ),
        ],
      ),
    );
  }
}
