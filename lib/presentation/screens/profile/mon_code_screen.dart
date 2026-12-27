import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/utils/nom_utilisateur.dart';
import '../../../data/providers/providers.dart';
import '../../widgets/adaptive/adaptive.dart';
import '../../widgets/common/code_et_lien.dart';

/// Son code QR et son lien de contact, pour qu'on vous écrive sans rien
/// taper : la personne en face scanne le code depuis « Nouveau message », ou
/// touche le lien reçu.
///
/// Le code porte le lien lui-même (`lienContact`) : scanné par l'appareil
/// photo du téléphone plutôt que par Rempart, il ouvre aussi le contact.
class MonCodeScreen extends ConsumerWidget {
  const MonCodeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profil = ref.watch(currentProfileProvider).value;
    final lien = profil == null ? null : lienContact(profil.username);

    return AdaptiveScaffold(
      title: 'Mon code QR',
      previousPageTitle: 'Paramètres',
      body: lien == null
          ? const Center(child: CircularProgressIndicator.adaptive())
          : CodeEtLien(
              lien: lien,
              nom: profil!.name,
              identifiant: '@${profil.username}',
              explication: "Montrez ce code à quelqu'un : en le scannant depuis "
                  '« Nouveau message », il vous écrit directement, sans '
                  'risque de se tromper de personne.',
              partage: 'Écrivez-moi sur Rempart : $lien',
              libellePartage: 'Partager mon lien',
            ),
    );
  }
}
