import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/bot_gateway_constants.dart';
import '../../../data/models/user_bot.dart';
import '../../../data/providers/providers.dart';
import '../../widgets/adaptive/adaptive.dart';
import '../../widgets/bots/configuration_bot.dart';

/// Écran "Mes bots" : créer et gérer ses propres bots (à la BotFather).
///
/// Un bot créé ici est hébergé côté serveur ; l'utilisateur reçoit un token
/// révocable qu'il branche sur son agent externe (voir la Bot Gateway).
class MyBotsScreen extends ConsumerStatefulWidget {
  const MyBotsScreen({super.key});

  @override
  ConsumerState<MyBotsScreen> createState() => _MyBotsScreenState();
}

class _MyBotsScreenState extends ConsumerState<MyBotsScreen> {
  late Future<MyBotsList> _botsFuture;
  bool _busy = false;

  /// Dernier quota connu, pour désactiver le FAB "Créer" hors du FutureBuilder.
  BotQuota? _quota;

  @override
  void initState() {
    super.initState();
    _botsFuture = _load();
  }

  Future<MyBotsList> _load() {
    return ref.read(botGatewayServiceProvider).myBots();
  }

  void _refresh() {
    // Le menu de commandes des conversations lit sa propre copie de cette
    // liste, calculée une fois : sans ceci, un bot créé ou des commandes
    // changées ici n'y apparaissaient qu'au redémarrage de l'application
    // (vu le 2026-10-05 sur Tyrion, créé avec ses commandes, sans bouton).
    ref.invalidate(mesBotsProvider);
    setState(() {
      _botsFuture = _load();
    });
  }

  Future<void> _createBot() async {
    // Garde-fou : le serveur refuse (429) au-delà du quota, on l'anticipe pour
    // ne pas demander un nom en vain.
    final quota = _quota;
    if (quota != null && quota.isFull) {
      _snack('Limite atteinte : ${quota.limit} bots maximum.');
      return;
    }
    final saisie = await _askName();
    if (saisie == null) {
      return;
    }
    setState(() => _busy = true);
    try {
      final created = await ref
          .read(botGatewayServiceProvider)
          .createBot(
            saisie.nom,
            saisie.description,
            username: saisie.username,
          );
      if (mounted) {
        await _showToken(created);
        _refresh();
      }
    } catch (e) {
      _snack('Échec de la création : $e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _regenerateToken(UserBot bot) async {
    final ok = await showAdaptiveDialog<bool>(
      context: context,
      builder: (context) => DialogueAdaptatif(
        title: const Text('Régénérer le token ?'),
        content: Text(
          "L'ancien token de ${bot.name} cessera immédiatement de fonctionner. "
          'Mettez à jour votre agent avec le nouveau. Le bot et ses '
          'conversations sont conservés.',
        ),
        actions: [
          ActionDialogue(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          ActionDialogue(
            destructive: true,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Régénérer'),
          ),
        ],
      ),
    );
    if (ok != true) {
      return;
    }
    setState(() => _busy = true);
    try {
      final created =
          await ref.read(botGatewayServiceProvider).regenerateToken(bot.botId);
      if (mounted) {
        await _showToken(created, title: 'Nouveau token');
      }
    } catch (e) {
      _snack('Échec de la régénération : $e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// Met l'adresse Matrix du bot dans le presse-papier.
  ///
  /// C'est ce qu'on donne à un agent ou ce qu'on colle pour inviter le bot
  /// dans un groupe : l'information reste à portée, sans encombrer la fiche
  /// d'une suite de caractères que personne ne lit.
  Future<void> _copierAdresse(UserBot bot) async {
    await Clipboard.setData(ClipboardData(text: bot.mxid));
    _snack('Adresse de ${bot.name} copiée');
  }

  /// Met l'identifiant de la conversation avec le bot dans le presse-papier.
  ///
  /// Un agent qui écrit de lui-même (une alerte, une confirmation demandée
  /// avant d'agir) doit savoir où : c'est le `chat_id` de Telegram. Sans cela,
  /// il fallait le lire dans `getUpdates` avec curl. La conversation est créée
  /// si elle n'existe pas encore, comme pour l'ouvrir.
  Future<void> _copierConversation(UserBot bot) async {
    setState(() => _busy = true);
    try {
      final roomId = await _conversationAvec(bot);
      await Clipboard.setData(ClipboardData(text: roomId));
      _snack('Identifiant de la conversation avec ${bot.name} copié');
    } catch (e) {
      _snack('Impossible de trouver la conversation : $e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// La conversation avec son bot, créée si elle n'existe pas encore.
  ///
  /// Chiffrée si ce bot tient ses propres clés. Un bot piloté par la
  /// passerelle n'en a pas : son fil reste en clair, faute de quoi il ne
  /// lirait rien. Même règle que l'annuaire.
  Future<String> _conversationAvec(UserBot bot) async {
    final matrixService = ref.read(matrixServiceProvider);
    return matrixService.createDirectChat(
      bot.mxid,
      encrypted: await matrixService.saitDechiffrer(bot.mxid),
    );
  }

  Future<void> _configureBot(UserBot bot) async {
    try {
      final enregistre = await configurerBot(
        context,
        ref,
        bot,
        auDebutEnregistrement: () => setState(() => _busy = true),
      );
      if (!enregistre) return;
      _snack('Configuration enregistrée.');
      _refresh();
    } catch (e) {
      _snack('Échec de la configuration : $e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _toggleVisibility(UserBot bot) async {
    // Bot sous verrou de modération : republication refusée tant qu'il n'est pas
    // modifié. On l'explique sans aller au refus serveur.
    if (!bot.isPublic && bot.moderationReason.isNotEmpty) {
      _snack('Modifiez ce bot (Configurer) pour pouvoir le republier.');
      return;
    }
    if (!bot.isPublic && !await _confirmerPublication(bot)) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(botGatewayServiceProvider)
          .setBotVisibility(bot.botId, isPublic: !bot.isPublic);
      _snack(
        bot.isPublic
            // Retiré de l'annuaire, il répond encore à qui le connaît.
            ? '${bot.name} est retiré de l’annuaire.'
                '${bot.acces == null ? '' : ' Pour limiter qui lui écrit : « Qui peut lui écrire ».'}'
            : "${bot.name} est visible dans l'annuaire.",
      );
      _refresh();
    } catch (e) {
      _snack('Échec du changement de visibilité : $e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// Publier ouvre le bot à tous : on le dit avant.
  Future<bool> _confirmerPublication(UserBot bot) async {
    final ok = await showAdaptiveDialog<bool>(
      context: context,
      builder: (context) => DialogueAdaptatif(
        title: Text('Publier ${bot.name} ?'),
        content: Text(
          'Il apparaîtra dans l’annuaire des bots et tout le monde pourra '
          'lui écrire.'
          '${bot.acces == 'choisis' ? ' La limite aux personnes choisies sera levée.' : ''}',
        ),
        actions: [
          ActionDialogue(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          ActionDialogue(
            principale: true,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Publier'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  /// Ouvre la conversation avec son propre bot.
  ///
  /// Le seul moyen de vérifier qu'un agent répond : sans cela, le bot n'est
  /// joignable que par l'annuaire, et uniquement s'il a été rendu public.
  Future<void> _ouvrirChat(UserBot bot) async {
    setState(() => _busy = true);
    try {
      final roomId = await _conversationAvec(bot);
      if (mounted) {
        context.pushReplacement('/chat/$roomId');
      }
    } catch (e) {
      _snack("Impossible d'ouvrir la conversation : $e");
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _confirmDelete(UserBot bot) async {
    final ok = await showAdaptiveDialog<bool>(
      context: context,
      builder: (context) => DialogueAdaptatif(
        title: const Text('Supprimer le bot ?'),
        content: Text(
          'Le bot ${bot.name} cessera de répondre. Ses conversations seront '
          'effacées, chez vous comme chez ceux qui lui écrivaient, et il '
          'quittera ses groupes. Son nom redeviendra libre pour un nouveau '
          'bot. Cette action est définitive.',
        ),
        actions: [
          ActionDialogue(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          ActionDialogue(
            destructive: true,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (ok != true) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(botGatewayServiceProvider).deleteBot(bot.botId);
      _refresh();
    } catch (e) {
      _snack('Échec de la suppression : $e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<({String nom, String username, String description})?> _askName() {
    return showAdaptiveDialog<
        ({String nom, String username, String description})>(
      context: context,
      builder: (context) => const _DialogueNouveauBot(),
    );
  }

  Future<void> _showToken(CreatedBot bot, {String title = 'Bot créé'}) {
    final theme = Theme.of(context);
    return showAdaptiveDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => DialogueAdaptatif(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(bot.name, style: theme.textTheme.titleSmall),
            const SizedBox(height: 12),
            const Text(
              "Token d'API (affiché une seule fois). Donnez-le à votre agent, "
              'jamais à un tiers. Perdu ou compromis : régénérez-le depuis le '
              'menu du bot.',
            ),
            const SizedBox(height: 12),
            _ValeurCopiable(bot.apiToken),
            // Un token sans l'adresse a laquelle le presenter ne sert a rien :
            // la personne repart avec un secret et aucune idee de ce qu'elle
            // doit appeler. Les trois voies sont nommees parce qu'elles ne se
            // devinent pas, et que le webhook evite d'ecrire une boucle
            // d'attente a ceux qui ont deja un serveur.
            if (BotGatewayConstants.baseUrl.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text('Où le présenter', style: theme.textTheme.titleSmall),
              const SizedBox(height: 6),
              _ValeurCopiable(BotGatewayConstants.baseUrl),
              const SizedBox(height: 8),
              Text(
                'En-tête « Authorization: Bearer <token> ». Trois façons de '
                'brancher votre agent :\n'
                '· /v1/getUpdates, vous relevez les messages ;\n'
                '· /v1/setWebhook, Rempart les pousse chez vous ;\n'
                '· /mcp, pour un client MCP, sans rien écrire.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
        actions: [
          ActionDialogue(
            principale: true,
            onPressed: () => Navigator.pop(context),
            child: const Text("J'ai noté"),
          ),
        ],
      ),
    );
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final quotaFull = _quota?.isFull ?? false;
    return AdaptiveScaffold(
      title: 'Mes bots',
      floatingActionButton: FloatingActionButton(
        onPressed: (_busy || quotaFull) ? null : _createBot,
        backgroundColor: quotaFull
            ? Theme.of(context).colorScheme.surfaceContainerHighest
            : null,
        // Le compteur de quota juste au-dessus dit déjà « n / 10 bots » :
        // écrire « Limite atteinte » sur le bouton le répétait, et l'étiquette
        // débordait de la pastille.
        tooltip: quotaFull ? 'Limite de bots atteinte' : 'Créer un bot',
        child: const Icon(Icons.add),
      ),
      body: Stack(
        children: [
          RefreshIndicator(
            onRefresh: () async => _refresh(),
            child: FutureBuilder<MyBotsList>(
              future: _botsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator.adaptive());
                }
                if (snapshot.hasError) {
                  return _ErrorView(
                    message: '${snapshot.error}',
                    onRetry: _refresh,
                  );
                }
                final bots = snapshot.data?.bots ?? const <UserBot>[];
                final quota = snapshot.data?.quota;
                // Mémorise le quota pour l'état du FAB (hors de ce builder).
                // Post-frame pour ne pas appeler setState pendant le build ;
                // comparaison par valeur pour ne pas reboucler.
                if (quota != null &&
                    (quota.used != _quota?.used ||
                        quota.limit != _quota?.limit)) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) setState(() => _quota = quota);
                  });
                }
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(
                      'Créez un bot piloté par VOTRE agent externe. Le bot est '
                      'hébergé par Rempart ; vous recevez un token pour brancher '
                      'votre agent. Un bot créé ici ne chiffre pas ses '
                      'conversations.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.outline,
                          ),
                    ),
                    if (quota != null) ...[
                      const SizedBox(height: 12),
                      _QuotaIndicator(quota: quota),
                    ],
                    const SizedBox(height: 16),
                    if (bots.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: Text('Aucun bot pour le moment.'),
                        ),
                      )
                    else
                      for (final bot in bots)
                        _BotTile(
                          onOuvrirChat: _busy ? null : () => _ouvrirChat(bot),
                          onCopierAdresse:
                              _busy ? null : () => _copierAdresse(bot),
                          onCopierConversation:
                              _busy ? null : () => _copierConversation(bot),
                          bot: bot,
                          onConfigure: _busy ? null : () => _configureBot(bot),
                          onAcces: _busy
                              ? null
                              : () async {
                                  await context.push(
                                    '/my-bots/${bot.botId}/acces',
                                  );
                                  if (mounted) _refresh();
                                },
                          onRegenerate:
                              _busy ? null : () => _regenerateToken(bot),
                          onToggleVisibility:
                              _busy ? null : () => _toggleVisibility(bot),
                          onDelete: _busy ? null : () => _confirmDelete(bot),
                        ),
                    const SizedBox(height: 8),
                    const _CarteBoutique(),
                  ],
                );
              },
            ),
          ),
          if (_busy)
            const ColoredBox(
              color: Color(0x66000000),
              child: Center(child: CircularProgressIndicator.adaptive()),
            ),
        ],
      ),
    );
  }
}

/// Indicateur de quota : "X / N bots", avec un ton d'alerte à la limite.
/// Une valeur à recopier ailleurs (le token, l'adresse de la passerelle),
/// avec son bouton de copie au bout de la ligne : sélectionner à la main une
/// suite de quarante caractères en oublie un sur deux essais. La coche qui
/// remplace l'icône confirme la copie dans la fenêtre même, là où une
/// SnackBar resterait cachée sous la barrière du dialogue.
class _ValeurCopiable extends StatefulWidget {
  const _ValeurCopiable(this.valeur);

  final String valeur;

  @override
  State<_ValeurCopiable> createState() => _ValeurCopiableState();
}

class _ValeurCopiableState extends State<_ValeurCopiable> {
  bool _copiee = false;

  Future<void> _copier() async {
    await Clipboard.setData(ClipboardData(text: widget.valeur));
    if (mounted) setState(() => _copiee = true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.only(left: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: SelectableText(
              widget.valeur,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
          ),
          IconButton(
            tooltip: _copiee ? 'Copié' : 'Copier',
            onPressed: _copier,
            icon: Icon(_copiee ? Icons.check : Icons.copy, size: 18),
          ),
        ],
      ),
    );
  }
}

class _QuotaIndicator extends StatelessWidget {
  const _QuotaIndicator({required this.quota});

  final BotQuota quota;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final full = quota.isFull;
    final color = full ? theme.colorScheme.error : theme.colorScheme.outline;
    return Row(
      children: [
        Icon(
          full ? Icons.block : Icons.smart_toy_outlined,
          size: 16,
          color: color,
        ),
        const SizedBox(width: 6),
        Text(
          quota.limit > 0
              ? '${quota.used} / ${quota.limit} bots'
              : '${quota.used} bot${quota.used > 1 ? 's' : ''}',
          style: theme.textTheme.bodySmall?.copyWith(
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (full) ...[
          const SizedBox(width: 6),
          Text(
            '· limite atteinte',
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
        ],
      ],
    );
  }
}

class _BotTile extends StatelessWidget {
  const _BotTile({
    required this.bot,
    required this.onOuvrirChat,
    required this.onCopierAdresse,
    required this.onCopierConversation,
    required this.onConfigure,
    required this.onAcces,
    required this.onRegenerate,
    required this.onToggleVisibility,
    required this.onDelete,
  });

  final UserBot bot;
  final VoidCallback? onOuvrirChat;
  final VoidCallback? onCopierAdresse;
  final VoidCallback? onCopierConversation;
  final VoidCallback? onConfigure;
  final VoidCallback? onAcces;
  final VoidCallback? onRegenerate;
  final VoidCallback? onToggleVisibility;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = onOuvrirChat != null ||
        onCopierAdresse != null ||
        onCopierConversation != null ||
        onConfigure != null ||
        onRegenerate != null ||
        onToggleVisibility != null ||
        onDelete != null;
    // L'adresse du bot passe par « Copier l'adresse » : affichée ici, elle
    // prenait la place de la description sans rien dire de ce que le bot fait.
    final subtitle = bot.description.isEmpty
        ? 'Aucune description'
        : bot.description;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Column(
        children: [
          if (bot.moderationReason.isNotEmpty)
            _ModerationBanner(reason: bot.moderationReason),
          ListTile(
            // La carte suit son texte : réserver trois lignes dès qu'il y a une
            // description laissait un vide sous celles qui n'en font qu'une.
            // Courte, l'avatar se centre ; haute, il se cale près du nom.
            titleAlignment: ListTileTitleAlignment.titleHeight,
            leading: CircleAvatar(
              backgroundColor: theme.colorScheme.primaryContainer,
              child: Icon(Icons.smart_toy_outlined,
                  color: theme.colorScheme.primary),
            ),
            title: Row(
              children: [
                Flexible(
                    child: Text(bot.name, overflow: TextOverflow.ellipsis)),
                if (bot.managed) ...[
                  const SizedBox(width: 8),
                  const _Pastille(
                    icone: Icons.verified_outlined,
                    texte: 'Rempart',
                  ),
                ],
                if (bot.isPublic) ...[
                  const SizedBox(width: 8),
                  const _Pastille(icone: Icons.public, texte: 'Public'),
                ],
              ],
            ),
            subtitle: Text(
              subtitle,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
            trailing: MenuAdaptatif<String>(
              enabled: enabled,
              onSelected: (value) {
                if (value == 'chat') {
                  onOuvrirChat?.call();
                } else if (value == 'adresse') {
                  onCopierAdresse?.call();
                } else if (value == 'conversation') {
                  onCopierConversation?.call();
                } else if (value == 'configure') {
                  onConfigure?.call();
                } else if (value == 'acces') {
                  onAcces?.call();
                } else if (value == 'regenerate') {
                  onRegenerate?.call();
                } else if (value == 'visibility') {
                  onToggleVisibility?.call();
                } else if (value == 'delete') {
                  onDelete?.call();
                }
              },
              entrees: [
                // En tête : c'est l'action qu'on vient chercher le plus souvent,
                // parler à son bot pour vérifier que l'agent répond bien.
                const EntreeMenu(
                  valeur: 'chat',
                  libelle: 'Ouvrir la conversation',
                  icone: Icons.chat_bubble_outline,
                ),
                const EntreeMenu(
                  valeur: 'adresse',
                  libelle: "Copier l'adresse du bot",
                  icone: Icons.alternate_email,
                ),
                // Pour l'agent qui écrit de lui-même : il lui faut le salon
                // où écrire, que Rempart n'affiche nulle part.
                const EntreeMenu(
                  valeur: 'conversation',
                  libelle: "Copier l'identifiant de la conversation",
                  icone: Icons.tag,
                ),
                const EntreeMenu(
                  valeur: 'configure',
                  libelle: 'Configurer',
                  icone: Icons.tune,
                ),
                if (bot.acces != null)
                  const EntreeMenu(
                    valeur: 'acces',
                    libelle: 'Qui peut lui écrire',
                    icone: Icons.how_to_reg_outlined,
                  ),
                // Un agent livré n'est pas publiable : son persona est le
                // produit de la boutique, et l'ouvrir à l'annuaire ferait
                // répondre l'agent d'un client à tout le monde, aux frais de
                // l'exploitant qui l'héberge.
                if (!bot.managed)
                  EntreeMenu(
                    valeur: 'visibility',
                    libelle: bot.isPublic ? 'Rendre privé' : 'Rendre public',
                    icone: bot.isPublic ? Icons.lock_outline : Icons.public,
                  ),
                // Le token vit chez l'exploitant, qui fait tourner l'agent :
                // le régénérer couperait le service sans rien apporter.
                if (!bot.managed)
                  const EntreeMenu(
                    valeur: 'regenerate',
                    libelle: 'Régénérer le token',
                    icone: Icons.vpn_key_outlined,
                    destructive: true,
                  ),
                const EntreeMenu(
                  valeur: 'delete',
                  libelle: 'Supprimer',
                  icone: Icons.delete_outline,
                  destructive: true,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Bandeau sur un bot retiré de l'annuaire par la modération.
class _ModerationBanner extends StatelessWidget {
  const _ModerationBanner({required this.reason});

  final String reason;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.gavel, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              "Retiré de l'annuaire par la modération.\nMotif : $reason\n"
              'Modifiez ce bot (Configurer) pour pouvoir le republier.',
              style: TextStyle(color: scheme.onErrorContainer, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

/// Petit badge posé à côté du nom d'un bot : « Public » dans l'annuaire,
/// « Rempart » pour un agent livré par la boutique.
class _Pastille extends StatelessWidget {
  const _Pastille({required this.icone, required this.texte});

  final IconData icone;
  final String texte;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icone, size: 12, color: scheme.onSecondaryContainer),
          const SizedBox(width: 3),
          Text(
            texte,
            style: TextStyle(fontSize: 11, color: scheme.onSecondaryContainer),
          ),
        ],
      ),
    );
  }
}

/// Vitrine de la boutique, en pied de liste.
///
/// Elle vaut autant pour qui n'a aucun bot que pour qui en a déjà : écrire un
/// agent et en commander un ne s'adressent pas au même besoin. C'est aussi le
/// seul endroit visible, le menu principal ouvrant « Mes bots » directement
/// plutôt que l'onglet Bots.
class _CarteBoutique extends StatelessWidget {
  const _CarteBoutique();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text(
              "Pas d'agent à brancher ?",
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            Text(
              "Nous pouvons le construire et l'héberger pour vous. "
              'Il apparaîtra ici, prêt à répondre.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: () => context.push('/boutique-agents'),
              icon: const Icon(Icons.storefront),
              label: const Text('Boutique à agents'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 64),
        Icon(
          Icons.error_outline,
          size: 48,
          color: Theme.of(context).colorScheme.error,
        ),
        const SizedBox(height: 16),
        Center(child: Text(message, textAlign: TextAlign.center)),
        const SizedBox(height: 16),
        Center(
          child:
              FilledButton(onPressed: onRetry, child: const Text('Réessayer')),
        ),
      ],
    );
  }
}

/// Dialogue de création d'un bot : nom réel puis nom affiché.
///
/// Le nom réel devient le localpart Matrix (`@agent_bot:domaine`) et ne pourra
/// plus changer, un localpart Matrix étant immuable. On le valide donc avant
/// l'envoi, avec les mêmes règles que la gateway, pour éviter un aller-retour
/// réseau sur une faute de frappe. Le serveur reste l'autorité, notamment sur
/// l'unicité qu'on ne peut pas vérifier ici.
class _DialogueNouveauBot extends StatefulWidget {
  const _DialogueNouveauBot();

  @override
  State<_DialogueNouveauBot> createState() => _DialogueNouveauBotState();
}

class _DialogueNouveauBotState extends State<_DialogueNouveauBot> {
  static final _formeValide = RegExp(r'^[a-z0-9][a-z0-9_]*bot$');
  static const _prefixesReserves = ['rempart_', 'u_'];
  static const _longueurMin = 5;
  static const _longueurMax = 32;

  final _usernameController = TextEditingController();
  final _nomController = TextEditingController();
  final _descriptionController = TextEditingController();
  String? _erreur;

  @override
  void initState() {
    super.initState();
    _usernameController.addListener(_valider);
    // Le bouton suit aussi la description, obligatoire.
    _descriptionController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _nomController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  /// Renvoie le message d'erreur, ou null si le nom est acceptable.
  String? _controler(String saisie) {
    final candidat = saisie.trim().toLowerCase();
    if (candidat.isEmpty) return null; // Rien tapé : pas encore d'erreur.
    if (!candidat.endsWith('bot')) {
      return 'Doit se terminer par « bot »';
    }
    if (candidat.length < _longueurMin || candidat.length > _longueurMax) {
      return 'Entre $_longueurMin et $_longueurMax caractères';
    }
    if (!_formeValide.hasMatch(candidat)) {
      return 'Lettres non accentuées, chiffres et « _ » seulement';
    }
    if (_prefixesReserves.any(candidat.startsWith)) {
      return 'Ce préfixe est réservé';
    }
    return null;
  }

  void _valider() {
    final erreur = _controler(_usernameController.text);
    if (erreur != _erreur) {
      setState(() => _erreur = erreur);
    } else {
      // Le bouton dépend aussi du contenu, pas seulement de l'erreur.
      setState(() {});
    }
  }

  bool get _peutCreer {
    final candidat = _usernameController.text.trim();
    return candidat.isNotEmpty &&
        _controler(candidat) == null &&
        _descriptionController.text.trim().isNotEmpty;
  }

  void _creer() {
    if (!_peutCreer) return;
    final username = _usernameController.text.trim().toLowerCase();
    final nom = _nomController.text.trim();
    Navigator.pop(
      context,
      (
        nom: nom.isEmpty ? username : nom,
        username: username,
        description: _descriptionController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DialogueAdaptatif(
      title: const Text('Nouveau bot'),
      // Défilable : clavier ouvert, le dialogue n'a plus la place d'afficher
      // ses deux champs, et ce sont les explications du bas qui disparaissent.
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // La règle est AU-DESSUS du champ : en dessous, elle passe sous le
            // clavier, et le message d'erreur la remplace dès la première
            // frappe fautive. L'utilisateur ne saurait jamais qu'un nom de bot
            // doit finir par « bot ».
            Text(
              'Doit finir par « bot » (ex. agent_bot ou agentbot). '
              'Définitif, et toujours en minuscules.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _usernameController,
              autofocus: true,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Nom du bot',
                hintText: 'agent_bot',
                errorText: _erreur,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _nomController,
              decoration: const InputDecoration(
                labelText: 'Nom affiché (facultatif)',
                hintText: 'Agent',
                helperText: 'Modifiable à tout moment.',
                helperMaxLines: 3,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _descriptionController,
              minLines: 1,
              maxLines: 3,
              maxLength: 500,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Description',
                hintText: 'Répond à mes questions de cuisine',
                helperText: 'Obligatoire : à quoi sert ce bot, en une phrase.',
                helperMaxLines: 3,
                alignLabelWithHint: true,
              ),
              onSubmitted: (_) => _creer(),
            ),
          ],
        ),
      ),
      actions: [
        ActionDialogue(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        ActionDialogue(
          principale: true,
          onPressed: _peutCreer ? _creer : null,
          child: const Text('Créer'),
        ),
      ],
    );
  }
}
