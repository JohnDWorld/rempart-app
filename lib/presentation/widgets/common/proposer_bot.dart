import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../data/models/user_bot.dart';
import '../../../data/providers/providers.dart';
import '../../../data/services/bot_gateway_service.dart';
import '../adaptive/adaptive.dart';
import 'user_avatar.dart';

final _idDeBot = RegExp(r'^[0-9a-f]{16}$');

const _sansBot = 'Ce lien ne mène à aucun bot de Rempart. Il est faux, ou le '
    'bot a été supprimé.';

/// Montre le bot que désigne un lien ou un code QR, et propose de lui écrire.
///
/// Rien n'est créé avant « Écrire ». Que le bot réponde ou non ne se décide
/// pas ici : la passerelle seule le sait, et le dit à qui n'est pas choisi.
/// Avec [remplacer], l'écran d'où l'on vient cède sa place.
Future<void> proposerBot(
  BuildContext context,
  String id, {
  bool remplacer = false,
}) async {
  // Pris avant toute attente : l'écran appelant peut disparaître entre-temps.
  final conteneur = ProviderScope.containerOf(context, listen: false);
  final routeur = GoRouter.of(context);
  final navigateur = Navigator.of(context, rootNavigator: true);

  if (!_idDeBot.hasMatch(id)) {
    await _avertir(context, 'Lien sans bot', _sansBot);
    return;
  }

  final ({DirectoryBot bot, String? proprietaire}) trouve;
  String? proprietaire;
  _patienter(context);
  try {
    trouve = await conteneur.read(botGatewayServiceProvider).botLien(id);
  } catch (e) {
    debugPrint('Lien de bot : illisible ($e)');
    navigateur.pop();
    if (context.mounted) {
      final absent = e is BotGatewayException && e.statusCode == 404;
      await _avertir(
        context,
        absent ? 'Lien sans bot' : 'Vérification impossible',
        absent ? _sansBot : 'Vérifiez la connexion, puis réessayez.',
      );
    }
    return;
  }
  final sub = trouve.proprietaire;
  if (sub != null) {
    // Sans ce nom, la fiche reste juste : elle se passe de la ligne.
    try {
      final profils =
          await conteneur.read(profileServiceProvider).profilsParId([sub]);
      proprietaire = profils.firstOrNull?.name;
    } catch (e) {
      debugPrint('Lien de bot : propriétaire illisible ($e)');
    }
  }
  navigateur.pop();
  if (!context.mounted) return;

  final bot = trouve.bot;
  final nom = bot.name.isEmpty ? 'Bot sans nom' : bot.name;
  final client = conteneur.read(matrixClientProvider);
  final ecrire = await showAdaptiveDialog<bool>(
    context: context,
    builder: (context) => DialogueAdaptatif(
      title: Text(nom),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          UserAvatar(
            name: nom,
            mxc: bot.avatarUrl.isEmpty ? null : Uri.tryParse(bot.avatarUrl),
            client: client,
            size: 72,
          ),
          if (proprietaire != null) ...[
            const SizedBox(height: 12),
            Text('Bot de $proprietaire', textAlign: TextAlign.center),
          ],
          if (bot.description.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              bot.description,
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
      actions: [
        ActionDialogue(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Annuler'),
        ),
        ActionDialogue(
          principale: true,
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Écrire'),
        ),
      ],
    ),
  );
  if (!(ecrire ?? false) || !context.mounted) return;

  _patienter(context);
  try {
    final matrix = conteneur.read(matrixServiceProvider);
    final neuve = await matrix.trouverChatDirect(bot.mxid) == null;
    final roomId = await matrix.createDirectChat(
      bot.mxid,
      encrypted: neuve && await matrix.saitDechiffrer(bot.mxid),
    );
    if (neuve) {
      // Comme depuis l'annuaire : le bot salue, ou dit qu'il ne répond pas.
      unawaited(
        Future<void>.delayed(const Duration(seconds: 3)).then(
          (_) => matrix.sendTextMessage(roomId, '/start'),
        ),
      );
    }
    navigateur.pop();
    unawaited(
      remplacer
          ? routeur.pushReplacement('/chat/$roomId')
          : routeur.push('/chat/$roomId'),
    );
  } catch (e) {
    debugPrint('Lien de bot : conversation impossible ($e)');
    navigateur.pop();
    if (context.mounted) {
      await _avertir(
        context,
        'Conversation impossible',
        'Vérifiez la connexion, puis réessayez.',
      );
    }
  }
}

/// Une attente visible : la passerelle peut mettre quelques secondes.
void _patienter(BuildContext context) {
  unawaited(
    showAdaptiveDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator.adaptive()),
    ),
  );
}

Future<void> _avertir(BuildContext context, String titre, String texte) {
  return showAdaptiveDialog<void>(
    context: context,
    builder: (context) => DialogueAdaptatif(
      title: Text(titre),
      content: Text(texte),
      actions: [
        ActionDialogue(
          principale: true,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
