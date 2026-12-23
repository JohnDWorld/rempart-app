import 'package:material_ui/material_ui.dart';

import '../../../data/services/appairage_service.dart';
import '../adaptive/adaptive.dart';
import 'scanner_qr.dart';

/// Ouvre une session sur un autre appareil : viser le code qu'il affiche, puis
/// confirmer.
///
/// **Le seul chemin vers l'approbation.** Un lien arrivé de l'extérieur
/// ([depuisUnLien]) n'ouvre que ce scanner : reçu par message, il ne sert à
/// rien, on ne vise pas son propre écran.
Future<void> connecterUnAppareil(
  BuildContext context, {
  bool depuisUnLien = false,
}) async {
  final contenu = await scannerTexteQr(
    context,
    titre: 'Connecter un appareil',
    consigne: depuisUnLien
        ? "Par sécurité, visez à nouveau le code affiché par l'appareil à "
            'connecter.'
        : "Visez le code affiché par l'appareil à connecter.",
    accepter: (texte) => AppairageService.lireCode(texte) != null,
  );
  if (contenu == null || !context.mounted) return;

  // La confirmation vient après le scan et avant tout appel : ce geste donne
  // le compte à l'autre appareil.
  final accepte = await showAdaptiveAlert<bool>(
    context: context,
    title: 'Ouvrir une session ?',
    content: "N'acceptez que pour un de vos appareils, devant vous. Si "
        "quelqu'un vous a montré ou envoyé ce code, c'est un piège : il "
        'aurait votre compte.',
    cancelText: 'Annuler',
    confirmText: 'Ouvrir la session',
    isDestructive: true,
  );
  if (accepte != true || !context.mounted) return;

  String message;
  Color? fond;
  try {
    await AppairageService().approuver(contenu);
    message = "Session ouverte sur l'autre appareil.";
  } catch (e) {
    message = 'Connexion refusée : $e';
    if (context.mounted) fond = Theme.of(context).colorScheme.error;
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), backgroundColor: fond),
  );
}
