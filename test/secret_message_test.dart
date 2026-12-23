import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/core/utils/secret_message.dart';

void main() {
  group('ressembleAUnSecret', () {
    test('reconnaît un code envoyé seul', () {
      expect(ressembleAUnSecret('483920'), isTrue);
      expect(ressembleAUnSecret('  74920.'), isTrue);
      expect(ressembleAUnSecret('483 920'), isTrue);
    });

    test('un code envoyé seul reste masqué quel que soit son groupement', () {
      for (final texte in [
        '48 39 20',
        '12-34-56',
        '1234 56',
        '12 34 56 78',
        '1 2 3 4 5 6',
        '48-39-20.',
      ]) {
        expect(ressembleAUnSecret(texte), isTrue, reason: texte);
      }
    });

    test('une heure, une date, un montant ou une phrase restent lisibles', () {
      for (final texte in [
        '18h30',
        '18:30',
        '12 03 2026',
        '2026 03 12',
        '1 500 000',
        '12 500',
        'On sera 48 39 20 au total',
        'Rappelle au 12-34-56 demain',
      ]) {
        expect(ressembleAUnSecret(texte), isFalse, reason: texte);
      }
    });

    test('reconnaît un code annoncé', () {
      expect(ressembleAUnSecret('Ton code de vérification est 4839'), isTrue);
      expect(ressembleAUnSecret('OTP: 928374'), isTrue);
      // Vu en clair dans l'aperçu de la liste le 2026-08-25, alors que la
      // bulle le masquait bien.
      expect(ressembleAUnSecret("Le code d'entrée est 0672"), isTrue);
      expect(ressembleAUnSecret('le mdp du wifi : Maison2026x'), isTrue);
      expect(
        ressembleAUnSecret('Mot de passe du compte : Tr0ub4dour'),
        isTrue,
      );
    });

    test('reconnaît un code annoncé et groupé en deux fois trois', () {
      expect(ressembleAUnSecret('Votre code : 123 456'), isTrue);
      expect(ressembleAUnSecret('123-456 est votre code'), isTrue);
      expect(ressembleAUnSecret('Your code is 123 456'), isTrue);
    });

    test('reconnaît un mot de passe sans chiffre donné après deux-points', () {
      expect(ressembleAUnSecret('mot de passe : Azerty!'), isTrue);
      expect(ressembleAUnSecret('Wifi\nmdp: soleil\nBisous'), isTrue);
      expect(
        ressembleAUnSecret('mot de passe : je te le donne demain'),
        isFalse,
      );
    });

    test("un code postal ou un code de loi n'est pas un secret", () {
      expect(ressembleAUnSecret('Mon code postal est 56100'), isFalse);
      expect(ressembleAUnSecret('Le code civil de 1804'), isFalse);
      expect(
        ressembleAUnSecret('code postal 56100, code porte 4521'),
        isTrue,
      );
    });

    test("parler d'un mot de passe ne le masque pas", () {
      for (final texte in [
        "mot de passe : je l'ai oublié",
        'le mot de passe est changé',
        'Mot de passe : tu peux le réinitialiser',
      ]) {
        expect(ressembleAUnSecret(texte), isFalse, reason: texte);
      }
    });

    test('numéros de téléphone, dates, prix et IBAN restent lisibles', () {
      for (final texte in [
        'Appelle-moi au 06 12 34 56 78',
        '+33 6 12 34 56 78',
        '0612345678',
        'Pour le code, appelle le 0612345678',
        'Rendez-vous le 12/03/2026',
        '12-03-2026',
        '2026-12-22',
        "Confirmation pour le 12/03/2026, c'est noté",
        '25 000',
        'Ça coûte 1500 €',
        'Confirmation : 12500 euros virés',
        'Code promo : 15 000 € de remise',
        'FR76 3000 6000 0112 3456 7890 189',
        'Mon IBAN : FR7630006000011234567890189',
      ]) {
        expect(ressembleAUnSecret(texte), isFalse, reason: texte);
      }
    });

    test("un code à côté d'une date ou d'un prix reste masqué", () {
      expect(ressembleAUnSecret('Code 482913, valable le 12/03/2026'), isTrue);
      expect(ressembleAUnSecret('code porte 4521 15 euros'), isTrue);
      expect(ressembleAUnSecret('1234 5678'), isTrue);
    });

    test('laisse passer une conversation ordinaire', () {
      expect(ressembleAUnSecret('On se voit à 18h30 ?'), isFalse);
      expect(ressembleAUnSecret('2026'), isFalse, reason: 'une année');
      expect(ressembleAUnSecret('Ça fait 1500 euros'), isFalse);
      expect(ressembleAUnSecret('Oui'), isFalse);
      expect(ressembleAUnSecret(''), isFalse);
    });

    test('un mot-clé seul ne suffit pas, il faut aussi la forme du secret', () {
      expect(ressembleAUnSecret("J'ai oublié mon mot de passe"), isFalse);
      expect(ressembleAUnSecret('Tu as le code ?'), isFalse);
    });

    test('ignore un texte long, où le mot-clé ne prouve plus rien', () {
      final long = 'code ${'blabla ' * 60} 123456';
      expect(long.length, greaterThan(300));
      expect(ressembleAUnSecret(long), isFalse);
    });

    test("« code » dans un autre mot n'annonce rien", () {
      // `contains` trouvait « code » dans « codex », et un message d'agent
      // annonçant son modèle disparaissait derrière le masque. Le mot doit
      // être un mot, pas un morceau.
      expect(
        ressembleAUnSecret(
          'Nouvelle session démarrée !\n'
          'Model: gpt-5.6-sol\n'
          'Provider: openai-codex\n'
          'Context: 65K tokens',
        ),
        isFalse,
      );
    });

    test('les mots collés à un autre ne comptent pas non plus', () {
      for (final texte in [
        'le décodeur ffmpeg rend 4096 images',
        'la codebase fait 12000 lignes',
        'pinned le message abc123 du salon',
      ]) {
        expect(ressembleAUnSecret(texte), isFalse, reason: texte);
      }
    });

    test('mais le vrai mot annonce toujours un secret', () {
      // La correction ne doit pas ouvrir de brèche : mot entier, forme de
      // secret, le masque tient.
      expect(ressembleAUnSecret('ton code est 428193'), isTrue);
      expect(ressembleAUnSecret('mot de passe : Tr0ub4dour'), isTrue);
      expect(ressembleAUnSecret('code: ab12cd34'), isTrue);
    });
  });
}
