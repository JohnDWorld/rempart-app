import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/remplissage_externe.dart';
import '../../../data/providers/providers.dart';
import '../../../services/auth_service.dart';
import '../../../services/connexion_derivee.dart';
import '../../widgets/adaptive/adaptive.dart';
import '../../widgets/common/recovery_key_dialog.dart';

/// Le coffre de clés : est-il monté, et la clé de récupération est-elle
/// valable ? La mise en place se fait en tâche de fond à la connexion ; quand
/// elle n'a pas abouti, c'est ici qu'on la reprend. Rien n'y est jamais effacé.
class CoffreScreen extends ConsumerStatefulWidget {
  const CoffreScreen({super.key});

  @override
  ConsumerState<CoffreScreen> createState() => _CoffreScreenState();
}

class _CoffreScreenState extends ConsumerState<CoffreScreen> {
  final _motDePasse = TextEditingController();
  final _cle = TextEditingController();
  late final void Function() _arreterRemplissageExterne;
  bool _enCours = false;
  String? _erreur;
  String? _verdict;

  @override
  void initState() {
    super.initState();
    _arreterRemplissageExterne = ecouterRemplissageExterne(
      surMotDePasse: (valeur) => _motDePasse.text = valeur,
      surNouveauMotDePasse: (_) {},
    );
  }

  @override
  void dispose() {
    _arreterRemplissageExterne();
    _motDePasse.dispose();
    _cle.dispose();
    super.dispose();
  }

  Future<void> _avecLeMotDePasse(
    Future<bool> Function(String motDePasse) action,
  ) async {
    if (_motDePasse.text.isEmpty) return;
    setState(() {
      _enCours = true;
      _erreur = null;
    });
    try {
      final bon = await action(_motDePasse.text);
      if (!mounted) return;
      if (!bon) {
        setState(() => _erreur = 'Mot de passe incorrect');
        return;
      }
      TextInput.finishAutofillContext();
      _motDePasse.clear();
      ref.read(matrixStateNotifierProvider.notifier).state++;
      final cle = ref.read(authServiceProvider).consumePendingRecoveryKey();
      if (cle != null) unawaited(showRecoveryKeyDialog(context, cle));
    } catch (e) {
      debugPrint('Coffre : $e');
      if (mounted) {
        setState(
          () => _erreur = limiteDeDebit(e)
              ? 'Trop de tentatives. Réessayez plus tard.'
              : "La mise en place n'a pas abouti. Rien n'a été effacé : "
                  'vérifiez la connexion et réessayez.',
        );
      }
    } finally {
      if (mounted) setState(() => _enCours = false);
    }
  }

  Future<void> _verifierLaCle() async {
    if (_cle.text.trim().isEmpty) return;
    final ouvre = await ref
        .read(matrixServiceProvider)
        .coffreSOuvreAvec(_cle.text.trim());
    if (!mounted) return;
    setState(
      () => _verdict = ouvre
          ? 'Cette clé ouvre votre coffre'
          : "Cette clé n'ouvre pas votre coffre",
    );
  }

  @override
  Widget build(BuildContext context) {
    final pret = ref.watch(coffrePretProvider);
    final theme = Theme.of(context);
    final auth = ref.read(authServiceProvider);

    return AdaptiveScaffold(
      title: 'Coffre des clés',
      previousPageTitle: 'Paramètres',
      body: AutofillGroup(
        onDisposeAction: AutofillContextAction.cancel,
        child: ListView(
          padding: const EdgeInsets.all(RempartTokens.espaceL),
          children: [
            Text(
              switch (pret) {
                true => 'Votre coffre de clés est prêt',
                false => "Votre coffre de clés n'est pas prêt",
                null => 'État inconnu : la messagerie ne répond pas encore',
              },
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: RempartTokens.espaceS),
            Text(
              'Il garde les clés de vos messages chiffrés, pour les relire '
              'sur un nouvel appareil.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: RempartTokens.espaceXl),
            if (pret == true) ...[
              AdaptiveTextField(
                controller: _cle,
                label: 'Clé de récupération',
                autocorrect: false,
              ),
              const SizedBox(height: RempartTokens.espaceM),
              AdaptiveButton(
                onPressed: _verifierLaCle,
                child: const Text('Vérifier ma clé'),
              ),
              if (_verdict != null) ...[
                const SizedBox(height: RempartTokens.espaceS),
                Text(_verdict!),
              ],
              const SizedBox(height: RempartTokens.espaceXl),
              Text(
                'Clé perdue ou jamais affichée ? Votre mot de passe en crée '
                "une nouvelle. L'ancienne ne vaudra plus, vos messages restent.",
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: RempartTokens.espaceM),
            ],
            if (pret != null) ...[
              AdaptiveTextField(
                controller: _motDePasse,
                label: 'Mot de passe',
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                enabled: !_enCours,
              ),
              const SizedBox(height: RempartTokens.espaceM),
              AdaptiveButton(
                isLoading: _enCours,
                onPressed: () => _avecLeMotDePasse(
                  pret
                      ? auth.nouvelleCleDeRecuperation
                      : auth.mettreEnPlaceLeCoffre,
                ),
                child: Text(
                  pret ? 'Créer une nouvelle clé' : 'Mettre en place le coffre',
                ),
              ),
            ],
            if (_erreur != null) ...[
              const SizedBox(height: RempartTokens.espaceM),
              Text(
                _erreur!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// En tête de la liste des conversations, tant que le coffre n'est pas monté.
class BandeauCoffre extends ConsumerWidget {
  const BandeauCoffre({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // La fin d'une mise en place ne change aucun provider : on repose la
    // question à chaque synchronisation.
    ref.watch(syncTickProvider);
    final pret = ref.watch(coffrePretProvider);
    final aNoter = ref.watch(cleANoterProvider).value ?? false;
    // Pendant la mise en place, il n'y a encore rien à reprendre.
    if (ref.watch(authServiceProvider).miseEnPlaceDuCoffreEnCours ||
        pret == null ||
        (pret && !aNoter)) {
      return const SizedBox.shrink();
    }
    return AdaptiveListTile(
      leading: const Icon(Icons.key_off_outlined),
      title: Text(
        pret ? 'Clé de récupération pas notée' : 'Coffre des clés pas prêt',
      ),
      subtitle: Text(
        pret
            ? 'Toucher pour en créer une nouvelle'
            : 'Toucher pour le mettre en place',
      ),
      onTap: () => context.push('/settings/coffre'),
    );
  }
}
