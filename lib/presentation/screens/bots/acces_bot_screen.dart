import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/utils/nom_utilisateur.dart';
import '../../../data/models/profile.dart';
import '../../../data/models/user_bot.dart';
import '../../../data/providers/providers.dart';
import '../../widgets/adaptive/adaptive.dart';
import '../../widgets/common/code_et_lien.dart';
import '../../widgets/common/user_avatar.dart';

/// Plafond de la passerelle (`INVITES_MAX`).
const _invitesMax = 50;

/// Qui peut écrire à l'un de ses bots : tout le monde, ou soi et les personnes
/// choisies. Le refus est appliqué par la passerelle, cet écran ne fait que le
/// régler. Chaque geste est enregistré aussitôt.
class AccesBotScreen extends ConsumerStatefulWidget {
  const AccesBotScreen({required this.botId, super.key});

  final String botId;

  @override
  ConsumerState<AccesBotScreen> createState() => _AccesBotScreenState();
}

class _AccesBotScreenState extends ConsumerState<AccesBotScreen> {
  bool _chargement = true;
  bool _envoi = false;
  Object? _erreur;

  /// Nul après chargement : pas un de ses bots, ou un bot sans réglage.
  UserBot? _bot;
  final _profils = <String, Profile>{};

  @override
  void initState() {
    super.initState();
    unawaited(_charger());
  }

  Future<void> _charger() async {
    setState(() {
      _chargement = true;
      _erreur = null;
    });
    try {
      final liste = await ref.read(botGatewayServiceProvider).myBots();
      final bot = liste.bots
          .where((b) => b.botId == widget.botId && b.acces != null)
          .firstOrNull;
      final profils = await ref
          .read(profileServiceProvider)
          .profilsParId(bot?.invites ?? const []);
      if (!mounted) return;
      setState(() {
        _bot = bot;
        for (final p in profils) {
          _profils[p.id] = p;
        }
      });
    } catch (e) {
      debugPrint('réglage du bot illisible ($e)');
      if (mounted) setState(() => _erreur = e);
    } finally {
      if (mounted) setState(() => _chargement = false);
    }
  }

  /// Le choix s'affiche aussitôt ; refusé, l'ancien revient et on le dit.
  Future<void> _enregistrer({String? acces, List<String>? invites}) async {
    final avant = _bot!;
    final messager = ScaffoldMessenger.of(context);
    setState(() {
      _envoi = true;
      _bot = UserBot(
        botId: avant.botId,
        mxid: avant.mxid,
        name: avant.name,
        isPublic: avant.isPublic && acces != 'choisis',
        acces: acces ?? avant.acces,
        invites: invites ?? avant.invites,
      );
    });
    try {
      final apres = await ref
          .read(botGatewayServiceProvider)
          .setBotConfig(avant.botId, acces: acces, invites: invites);
      ref.invalidate(mesBotsProvider);
      if (mounted) setState(() => _bot = apres);
    } catch (e) {
      debugPrint('réglage du bot refusé ($e)');
      if (mounted) setState(() => _bot = avant);
      messager.showSnackBar(
        const SnackBar(
          content: Text(
            'Réglage non enregistré. Vérifiez la connexion et réessayez.',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _envoi = false);
    }
  }

  Future<void> _ajouter() async {
    final bot = _bot!;
    final choisie = await feuilleAdaptative<Profile>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _ChoisirPersonne(deja: bot.invites.toSet()),
    );
    if (choisie == null || !mounted) return;
    setState(() => _profils[choisie.id] = choisie);
    await _enregistrer(invites: [...bot.invites, choisie.id]);
  }

  void _partager(UserBot bot) {
    final lien = lienBot(bot.botId);
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => AdaptiveScaffold(
            title: 'Lien du bot',
            body: CodeEtLien(
              lien: lien,
              nom: bot.name,
              explication: bot.acces == 'choisis'
                  ? 'Le lien ne donne aucun droit : ce bot ne répond qu’à vous '
                      'et aux personnes de votre liste.'
                  : 'Toute personne qui ouvre ce lien peut lui écrire.',
              partage: 'Écrire à ${bot.name} sur Rempart : $lien',
              libellePartage: 'Partager le lien',
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveScaffold(
      title: 'Qui peut écrire à ce bot',
      body: _corps(context),
    );
  }

  Widget _corps(BuildContext context) {
    if (_chargement) {
      return const Center(child: CircularProgressIndicator.adaptive());
    }
    if (_erreur != null) {
      return _Message(
        'Impossible de lire ce réglage. Vérifiez la connexion.',
        action: FilledButton(
          onPressed: _charger,
          child: const Text('Réessayer'),
        ),
      );
    }
    final bot = _bot;
    if (bot == null) {
      return const _Message('Ce réglage n’est pas disponible pour ce bot.');
    }

    final theme = Theme.of(context);
    final choisis = bot.acces == 'choisis';
    final plein = bot.invites.length >= _invitesMax;
    return SafeArea(
      child: Column(
        children: [
          // La place est gardée : la liste ne saute pas à chaque envoi.
          SizedBox(
            height: 4,
            child: _envoi ? const LinearProgressIndicator() : null,
          ),
          Expanded(
            child: ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Text(bot.name, style: theme.textTheme.titleMedium),
                ),
                ListTile(
                  leading: const Icon(Icons.qr_code_2),
                  title: const Text('Lien et code QR'),
                  subtitle: const Text('Pour ouvrir la conversation avec lui.'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _partager(bot),
                ),
                const Divider(),
                RadioGroup<String>(
                  groupValue: bot.acces,
                  onChanged: (v) {
                    if (v != null && v != bot.acces && !_envoi) {
                      unawaited(_enregistrer(acces: v));
                    }
                  },
                  child: Column(
                    children: [
                      RadioListTile<String>(
                        value: 'choisis',
                        title: const Text('Moi et les personnes choisies'),
                        subtitle: Text(
                          bot.isPublic
                              ? 'Le bot sera retiré de l’annuaire.'
                              : 'Les autres reçoivent une phrase disant qu’il '
                                  'ne leur répond pas.',
                        ),
                      ),
                      const RadioListTile<String>(
                        value: 'tous',
                        title: Text('Tout le monde'),
                        subtitle: Text(
                          'Toute personne qui connaît son adresse.',
                        ),
                      ),
                    ],
                  ),
                ),
                if (choisis) ...[
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Text(
                      'Personnes choisies',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  if (bot.invites.isEmpty)
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: Text(
                        'Pour l’instant, vous seul pouvez lui écrire.',
                      ),
                    ),
                  for (final id in bot.invites) _ligne(bot, id),
                ],
              ],
            ),
          ),
          if (choisis)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (plein)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: Text('$_invitesMax personnes au plus.'),
                    ),
                  AdaptiveButton(
                    onPressed: _envoi || plein ? null : _ajouter,
                    child: const Text('Ajouter une personne'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _ligne(UserBot bot, String id) {
    final profil = _profils[id];
    final nom = profil?.name ?? 'Contact inconnu';
    return ListTile(
      leading: UserAvatar(name: nom, imageUrl: profil?.avatarUrl, size: 40),
      title: Text(nom, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: profil == null ? null : Text('@${profil.username}'),
      trailing: IconButton(
        tooltip: 'Retirer $nom',
        icon: const Icon(Icons.close),
        onPressed: _envoi
            ? null
            : () => _enregistrer(
                  invites: [
                    for (final autre in bot.invites)
                      if (autre != id) autre,
                  ],
                ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.texte, {this.action});

  final String texte;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(texte, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

/// La feuille d'ajout : un @nom exact trouve n'importe qui, un nom affiché
/// seulement parmi ses contacts (`profileSearchProvider`).
class _ChoisirPersonne extends ConsumerStatefulWidget {
  const _ChoisirPersonne({required this.deja});

  final Set<String> deja;

  @override
  ConsumerState<_ChoisirPersonne> createState() => _ChoisirPersonneState();
}

class _ChoisirPersonneState extends ConsumerState<_ChoisirPersonne> {
  Timer? _attente;
  String _terme = '';

  @override
  void dispose() {
    _attente?.cancel();
    super.dispose();
  }

  void _taper(String valeur) {
    _attente?.cancel();
    _attente = Timer(const Duration(milliseconds: 300), () {
      if (mounted) setState(() => _terme = valeur.trim());
    });
  }

  @override
  Widget build(BuildContext context) {
    // Le clavier pousse la feuille : sans cette marge, les résultats seraient
    // dessous.
    final clavier = MediaQuery.viewInsetsOf(context).bottom;
    final hauteur = MediaQuery.sizeOf(context).height;
    return Padding(
      padding: EdgeInsets.only(bottom: clavier),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: hauteur * 0.6),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                autofocus: true,
                autocorrect: false,
                onChanged: _taper,
                decoration: const InputDecoration(
                  labelText: '@nom ou nom d’un contact',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
            ),
            Expanded(child: _resultats(context)),
          ],
        ),
      ),
    );
  }

  Widget _resultats(BuildContext context) {
    if (_terme.isEmpty) {
      return const _Message(
        'Tapez le @nom exact d’une personne, ou le nom d’un de vos contacts.',
      );
    }
    final recherche = ref.watch(profileSearchProvider(_terme));
    return recherche.when(
      // Riverpod 3 retente seul une recherche en échec : on le dit sans
      // attendre la dernière tentative.
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator.adaptive()),
      error: (e, _) => _Message(
        'Recherche impossible. Vérifiez la connexion.',
        action: FilledButton(
          onPressed: () => ref.invalidate(profileSearchProvider(_terme)),
          child: const Text('Réessayer'),
        ),
      ),
      data: (profils) {
        final libres = [
          for (final p in profils)
            if (!widget.deja.contains(p.id)) p,
        ];
        if (libres.isEmpty) {
          return _Message(
            profils.isEmpty
                ? 'Aucun résultat. Hors de vos conversations, tapez le @nom '
                    'exact.'
                : 'Déjà dans la liste.',
          );
        }
        return ListView(
          children: [
            for (final p in libres)
              ListTile(
                leading:
                    UserAvatar(name: p.name, imageUrl: p.avatarUrl, size: 40),
                title: Text(p.name),
                subtitle: Text('@${p.username}'),
                onTap: () => Navigator.pop(context, p),
              ),
          ],
        );
      },
    );
  }
}
