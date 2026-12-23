import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:rempart_app/core/utils/nom_utilisateur.dart';
import 'package:rempart_app/core/utils/recherche_conversation.dart';

void main() {
  test('la recherche ignore accents et majuscules', () {
    expect(pourRecherche('Voici le Résumé'), contains(pourRecherche('resume')));
    expect(pourRecherche('resume'), contains(pourRecherche('RÉSUMÉ')));
  });

  setUpAll(() => initializeDateFormatting('fr_FR'));

  final jour = DateTime(2026, 11, 12, 9, 30);

  test('sans texte cherché, le bandeau invite à taper', () {
    expect(
      texteRecherche(
        recherche: '  ',
        resultats: 0,
        etat: EtatRecherche.complete,
      ),
      'Tapez pour rechercher dans cette conversation',
    );
  });

  test('le bandeau dit jusqu où la lecture est allée', () {
    expect(
      texteRecherche(
        recherche: 'facture',
        resultats: 3,
        etat: EtatRecherche.enCours,
        plusAncien: jour,
      ),
      "3 messages trouvés · lu jusqu'au 12 nov. 2026...",
    );
    expect(
      texteRecherche(
        recherche: 'facture',
        resultats: 1,
        etat: EtatRecherche.arretee,
        plusAncien: jour,
      ),
      "1 message trouvé · lu jusqu'au 12 nov. 2026",
    );
    expect(
      texteRecherche(
        recherche: 'facture',
        resultats: 0,
        etat: EtatRecherche.complete,
        plusAncien: jour,
      ),
      '0 message trouvé · toute la conversation',
    );
  });

  test('rien de lu encore : pas de date inventée', () {
    expect(
      texteRecherche(
        recherche: 'facture',
        resultats: 0,
        etat: EtatRecherche.enCours,
      ),
      "0 message trouvé · lecture de l'historique...",
    );
  });

  // La raison d'être de la carte : « aucun » ne vaut que sur tout l'historique.
  test('« aucun message ne contient » attend que tout soit lu', () {
    expect(
      detailAucunResultat(
        recherche: 'facture',
        etat: EtatRecherche.complete,
        plusAncien: jour,
      ),
      'Aucun message ne contient « facture »',
    );
    for (final etat in [EtatRecherche.enCours, EtatRecherche.arretee]) {
      expect(
        detailAucunResultat(
          recherche: 'facture',
          etat: etat,
          plusAncien: jour,
        ),
        isNot(contains('Aucun message')),
        reason: 'état $etat : il reste de l historique à lire',
      );
      expect(
        detailAucunResultat(
          recherche: 'facture',
          etat: etat,
          plusAncien: jour,
        ),
        contains('12 nov. 2026'),
      );
    }
    expect(titreAucunResultat(EtatRecherche.enCours), 'Recherche en cours...');
    expect(titreAucunResultat(EtatRecherche.complete), 'Aucun message trouvé');
    expect(titreAucunResultat(EtatRecherche.arretee), 'Aucun message trouvé');
  });

  test('des messages restés chiffrés interdisent de conclure sur tout', () {
    expect(
      texteRecherche(
        recherche: 'facture',
        resultats: 1,
        etat: EtatRecherche.complete,
        illisibles: 12,
      ),
      '1 message trouvé · 12 messages illisibles',
    );
    expect(
      detailAucunResultat(
        recherche: 'facture',
        etat: EtatRecherche.complete,
        illisibles: 1,
      ),
      'Aucun message lisible ne contient « facture » · '
      '1 message illisible sur cet appareil',
    );
  });
}
