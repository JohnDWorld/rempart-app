import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/theme.dart';
import '../adaptive/adaptive.dart';
import 'code_qr.dart';

/// Un lien à montrer en code QR, à partager ou à copier : le sien
/// (« Mon code QR ») comme celui d'un de ses bots.
class CodeEtLien extends StatelessWidget {
  const CodeEtLien({
    required this.lien,
    required this.nom,
    required this.explication,
    required this.partage,
    required this.libellePartage,
    this.identifiant,
    super.key,
  });

  final String lien;
  final String nom;
  final String? identifiant;
  final String explication;

  /// Le texte envoyé par la feuille de partage, lien compris.
  final String partage;
  final String libellePartage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(RempartTokens.espaceL),
      children: [
        Center(
          // Fond blanc dans les deux thèmes : un code clair sur fond sombre ne
          // se lit pas partout.
          child: Container(
            padding: const EdgeInsets.all(RempartTokens.espaceL),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
            ),
            child: CodeQr(lien),
          ),
        ),
        const SizedBox(height: RempartTokens.espaceL),
        Text(
          nom,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge,
        ),
        if (identifiant != null)
          Text(
            identifiant!,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium
                ?.copyWith(color: theme.colorScheme.primary),
          ),
        const SizedBox(height: RempartTokens.espaceL),
        Text(
          explication,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: RempartTokens.espaceXl),
        AdaptiveButton(
          onPressed: () =>
              SharePlus.instance.share(ShareParams(text: partage)),
          child: Text(libellePartage),
        ),
        const SizedBox(height: RempartTokens.espaceS),
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: lien));
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Lien copié')),
            );
          },
          child: const Text('Copier le lien'),
        ),
      ],
    );
  }
}
