import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/remplissage_externe.dart';
import '../../../core/utils/regles_mot_de_passe.dart';
import '../../../data/providers/providers.dart';
import '../../../data/services/matrix_service.dart';
import '../../../services/auth_service.dart';
import '../../../services/connexion_derivee.dart';
import '../../widgets/adaptive/adaptive.dart';
import '../../widgets/common/recovery_key_dialog.dart';

/// Changement du mot de passe du compte.
///
/// Ce mot de passe n'en est pas seulement un : l'appareil en dérive aussi la
/// phrase secrète du coffre de clés E2E (SSSS), d'où le déroulé en deux temps.
///
/// L'ordre est le point important. On re-chiffre le coffre **avant** de changer
/// le mot de passe Supabase : tant que ce dernier n'a pas bougé, l'ancienne
/// phrase reste celle du compte, donc un échec se rattrape par un simple
/// nouvel essai. Dans l'autre sens, un échec laisserait un compte au nouveau
/// mot de passe et des clés fermées par l'ancien, que l'utilisateur vient
/// d'abandonner : plus rien à retenter, seule la clé de récupération sauverait
/// la mise.
class ChangerMotDePasseScreen extends ConsumerStatefulWidget {
  const ChangerMotDePasseScreen({super.key});

  @override
  ConsumerState<ChangerMotDePasseScreen> createState() =>
      _ChangerMotDePasseScreenState();
}

class _ChangerMotDePasseScreenState
    extends ConsumerState<ChangerMotDePasseScreen> {
  final _actuelController = TextEditingController();
  final _nouveauController = TextEditingController();
  final _confirmationController = TextEditingController();

  bool _enCours = false;

  /// Ce que fait l'app en ce moment, affiché sous le bouton. L'opération dure
  /// plusieurs secondes et touche aux clés : mieux vaut dire où on en est.
  String? _etape;

  String? _erreur;

  late final void Function() _arreterRemplissageExterne;

  @override
  void initState() {
    super.initState();
    _arreterRemplissageExterne = ecouterRemplissageExterne(
      surMotDePasse: (valeur) => _remplir(_actuelController, valeur),
      // Un mot de passe engendré vaut pour la saisie et sa confirmation.
      surNouveauMotDePasse: (valeur) {
        _remplir(_nouveauController, valeur);
        _remplir(_confirmationController, valeur);
      },
    );
  }

  void _remplir(TextEditingController controleur, String valeur) {
    if (controleur.text != valeur) controleur.text = valeur;
  }

  @override
  void dispose() {
    _arreterRemplissageExterne();
    _actuelController.dispose();
    _nouveauController.dispose();
    _confirmationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AdaptiveScaffold(
      title: 'Changer le mot de passe',
      previousPageTitle: 'Paramètres',
      // Sans ce groupe, seul le champ au focus existe dans la page web, et un
      // gestionnaire de mots de passe ne voit pas les autres. `cancel` : quitter
      // l'écran ne propose pas d'enregistrer un mot de passe non changé.
      body: AutofillGroup(
        onDisposeAction: AutofillContextAction.cancel,
        child: ListView(
          padding: const EdgeInsets.all(RempartTokens.espaceL),
          children: [
            Container(
              padding: const EdgeInsets.all(RempartTokens.espaceL),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(RempartTokens.rayonCarte),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.key, size: 20, color: theme.colorScheme.primary),
                  const SizedBox(width: RempartTokens.espaceM),
                  Expanded(
                    child: Text(
                      'Votre mot de passe déverrouille aussi vos clés de '
                      'chiffrement. Elles seront re-chiffrées au passage, et une '
                      'nouvelle clé de récupération vous sera montrée : '
                      "l'ancienne ne fonctionnera plus.",
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: RempartTokens.espaceXl),
            AdaptiveTextField(
              controller: _actuelController,
              label: 'Mot de passe actuel',
              obscureText: true,
              autofillHints: const [AutofillHints.password],
              enabled: !_enCours,
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: RempartTokens.espaceL),
            AdaptiveTextField(
              controller: _nouveauController,
              label: 'Nouveau mot de passe',
              helperText: consigneMotDePasse,
              obscureText: true,
              autofillHints: const [AutofillHints.newPassword],
              enabled: !_enCours,
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: RempartTokens.espaceL),
            AdaptiveTextField(
              controller: _confirmationController,
              label: 'Confirmer le nouveau mot de passe',
              obscureText: true,
              autofillHints: const [AutofillHints.newPassword],
              enabled: !_enCours,
              onSubmitted: (_) => _enCours ? null : _changer(),
            ),
            if (_erreur != null) ...[
              const SizedBox(height: RempartTokens.espaceL),
              Text(
                _erreur!,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: RempartTokens.espaceXl),
            AdaptiveButton(
              onPressed: _enCours ? null : _changer,
              isLoading: _enCours,
              child: const Text('Changer le mot de passe'),
            ),
            if (_etape != null) ...[
              const SizedBox(height: RempartTokens.espaceM),
              Text(
                _etape!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Règles alignées sur l'inscription : un mot de passe refusé à la création
  /// ne doit pas devenir acceptable en le changeant.
  String? _valider(String nouveau, String confirmation) {
    final probleme = problemeMotDePasse(nouveau);
    if (probleme != null) return probleme;
    if (nouveau != confirmation) {
      return 'Les deux saisies ne correspondent pas';
    }
    return null;
  }

  Future<void> _changer() async {
    final actuel = _actuelController.text;
    final nouveau = _nouveauController.text;

    final probleme = _valider(nouveau, _confirmationController.text);
    if (probleme != null) {
      setState(() => _erreur = probleme);
      return;
    }
    if (actuel == nouveau) {
      setState(() => _erreur = 'Le nouveau mot de passe est identique à '
          "l'actuel");
      return;
    }

    setState(() {
      _enCours = true;
      _erreur = null;
      _etape = 'Vérification du mot de passe actuel…';
    });

    final auth = ref.read(authServiceProvider);
    final matrix = ref.read(matrixServiceProvider);

    try {
      // La phrase qui ouvre le coffre aujourd'hui : dérivée du mot de passe,
      // ou le mot de passe tel quel pour un compte d'avant la dérivation.
      final ancienne = await auth.verifierMotDePasse(actuel);
      if (ancienne == null) {
        _echouer('Mot de passe actuel incorrect');
        return;
      }
      final nouveaux = await auth.deriver(nouveau);

      final motDePasseMatrix = await auth.motDePasseMatrix();
      if (motDePasseMatrix == null) {
        _echouer('Session Matrix introuvable, reconnectez-vous');
        return;
      }

      // La mise en place lancée à la connexion peut encore tourner.
      await auth.awaitE2eSetup();

      // 1. Le coffre de clés d'abord. S'il résiste, on s'arrête ici : le compte
      // n'a pas bougé, l'utilisateur peut retenter avec le même mot de passe.
      setState(() => _etape = 'Re-chiffrement de vos clés…');
      String? cleARetenir;
      try {
        // Un essai précédent a pu laisser le coffre sur le nouveau. On le
        // re-chiffre quand même : sa clé n'a peut-être jamais été montrée.
        cleARetenir = await matrix.rechiffrerSsss(
          await matrix.coffreSOuvreAvec(nouveaux.coffre)
              ? nouveaux.coffre
              : ancienne,
          nouveaux.coffre,
          motDePasseMatrix,
        );
        // Une clé encore en attente d'affichage ne vaut plus rien.
        auth.consumePendingRecoveryKey();
      } catch (e) {
        debugPrint('Mot de passe: re-chiffrement SSSS échoué: $e');
        _echouer(
          "Vos clés de chiffrement n'ont pas pu être re-chiffrées. Le mot de "
          "passe n'a pas été changé : réessayez avec le même nouveau mot de "
          'passe.',
        );
        return;
      }

      // 2. Le compte ensuite. Un seul appel réseau, mais s'il rate on remet le
      // coffre sur l'ancienne phrase pour revenir exactement à l'état initial.
      setState(() => _etape = 'Enregistrement du nouveau mot de passe…');
      bool? pris = true;
      try {
        await auth.enregistrerMotDePasse(nouveaux);
      } catch (e) {
        debugPrint('Mot de passe: changement Supabase échoué: $e');
        // La réponse a pu se perdre alors que le serveur l'avait pris : ramener
        // le coffre l'enfermerait derrière un mot de passe abandonné.
        pris = await auth.motDePasseApplique(nouveaux);
      }
      if (pris == null) {
        _echouer(
          'Le serveur ne répond pas : impossible de savoir si le mot de passe '
          'a changé. Vos clés sont passées sur le nouveau. Une fois la '
          "connexion revenue, essayez-le : s'il est refusé, relancez avec le "
          'même nouveau mot de passe.',
        );
        await _montrerCle(cleARetenir);
        return;
      }
      if (!pris) {
        final cleApresRetour = await _revenirEnArriere(
          matrix,
          nouveaux.coffre,
          ancienne,
          motDePasseMatrix,
        );
        if (cleApresRetour != null) {
          // Retour en arrière réussi : le coffre est de nouveau sur l'ancien
          // mot de passe, mais sa clé de récupération a changé au passage.
          await _montrerCle(cleApresRetour);
          _echouer(
            "Le mot de passe n'a pas pu être changé. Rien n'a bougé, mais "
            'notez la nouvelle clé de récupération affichée.',
          );
        } else {
          // Ni l'un ni l'autre : le coffre est sur le nouveau mot de passe,
          // que le compte ne connaît pas. La clé affichée est la seule issue.
          await _montrerCle(cleARetenir);
          _echouer(
            "Le mot de passe n'a pas pu être changé, mais vos clés sont "
            'passées sur le nouveau. Conservez la clé de récupération '
            'affichée et réessayez le changement.',
          );
        }
        return;
      }

      // Propose au gestionnaire de mots de passe de retenir le nouveau.
      TextInput.finishAutofillContext();
      await _montrerCle(cleARetenir);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Mot de passe changé')),
      );
      await Navigator.of(context).maybePop();
    } catch (e) {
      _echouer(
        limiteDeDebit(e)
            ? 'Trop de tentatives. Réessayez plus tard.'
            : 'Changement impossible : $e',
      );
    } finally {
      if (mounted) setState(() => _enCours = false);
    }
  }

  /// Remet le coffre sur [cible] après un changement de compte manqué. Rend la
  /// nouvelle clé de récupération, ou null si le retour a échoué lui aussi.
  Future<String?> _revenirEnArriere(
    MatrixService matrix,
    String depuis,
    String cible,
    String motDePasseMatrix,
  ) async {
    if (mounted) {
      setState(() => _etape = 'Retour en arrière sur vos clés…');
    }
    try {
      return await matrix.rechiffrerSsss(depuis, cible, motDePasseMatrix);
    } catch (e) {
      debugPrint('Mot de passe: retour en arrière SSSS échoué: $e');
      return null;
    }
  }

  Future<void> _montrerCle(String? cle) async {
    if (cle == null || !mounted) return;
    await showRecoveryKeyDialog(context, cle);
  }

  void _echouer(String message) {
    if (!mounted) return;
    setState(() {
      _erreur = message;
      _etape = null;
    });
  }
}
