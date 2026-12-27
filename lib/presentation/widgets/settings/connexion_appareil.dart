import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/utils/appairage_crypto.dart';
import '../../../data/services/appairage_service.dart';
import '../../../data/services/matrix_service.dart';
import '../adaptive/adaptive.dart';
import 'scanner_qr.dart';
import 'verification_appareil.dart';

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
  // le compte à l'autre appareil. C'est la seule, l'historique compris.
  final accepte = await showAdaptiveAlert<bool>(
    context: context,
    title: 'Connecter cet appareil ?',
    content: 'Il aura votre compte et lira vos messages, anciens compris. '
        "N'acceptez que pour un de vos appareils, devant vous. Si quelqu'un "
        "vous a montré ou envoyé ce code, c'est un piège.",
    cancelText: 'Annuler',
    confirmText: 'Connecter',
    isDestructive: true,
  );
  if (accepte != true || !context.mounted) return;

  String message;
  Color? fond;
  try {
    await AppairageService().approuver(contenu);
    message = "Session ouverte sur l'autre appareil.";
    unawaited(_confirmer(AppairageService.lireCode(contenu)!.secret));
  } catch (e) {
    message = 'Connexion refusée : $e';
    if (context.mounted) fond = Theme.of(context).colorScheme.error;
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), backgroundColor: fond),
  );
}

/// Fait confirmer la nouvelle session par ce téléphone, sans second « oui ».
Future<void> _confirmer(String secret) async {
  final demande = await MatrixService.instance
      .confirmerSessionParQr(idSessionMatrix(secretDepuisTexte(secret)));
  if (demande != null) {
    await ouvrirVerification(demande, nousAvonsDemande: true);
  }
}
