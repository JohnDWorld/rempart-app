import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/compression_image.dart';

/// Ce qu'on allège, et ce qu'on laisse tranquille.
///
/// La compression touche des photos que l'utilisateur ne reverra pas en
/// original : se tromper de cible abîme une image sans recours.
void main() {
  group('coteVignette', () {
    // La formule du codec Android (`Bitmap.calcScale` de
    // flutter_image_compress) : il divise par le plus petit des deux
    // rapports, sans jamais agrandir.
    (int, int) sortie(int l, int h, int cote) {
      final echelle = [
        1.0,
        [l / cote, h / cote].reduce((a, b) => a < b ? a : b)
      ].reduce((a, b) => a > b ? a : b);
      return ((l / echelle).toInt(), (h / echelle).toInt());
    }

    test('le plus grand côté tombe à 800 px, dans les deux orientations', () {
      for (final (l, h) in [(4000, 3000), (3000, 4000), (4032, 3024)]) {
        final (sl, sh) = sortie(l, h, CompressionImage.coteVignette(l, h, 800));
        expect(sl > sh ? sl : sh, 800, reason: '$l×$h donne $sl×$sh');
      }
    });

    test('jamais au-delà de 800 px, quelles que soient les proportions', () {
      for (var l = 801; l < 6000; l += 37) {
        for (final h in [100, 799, 801, 1080, 2999, 4001]) {
          final (sl, sh) =
              sortie(l, h, CompressionImage.coteVignette(l, h, 800));
          expect(sl <= 800 && sh <= 800, isTrue, reason: '$l×$h donne $sl×$sh');
        }
      }
    });

    test('une petite image garde sa taille', () {
      expect(sortie(640, 480, CompressionImage.coteVignette(640, 480, 800)),
          (640, 480));
    });
  });

  group('poidsLisible', () {
    test('les petits fichiers en kilo-octets', () {
      expect(CompressionImage.poidsLisible(150 * 1024), '150 Ko');
    });

    test('les gros en mega-octets, avec une décimale', () {
      expect(CompressionImage.poidsLisible(3 * 1024 * 1024), '3.0 Mo');
    });

    test('la bascule se fait à un mega-octet', () {
      expect(CompressionImage.poidsLisible(1024 * 1024 - 1), '1024 Ko');
      expect(CompressionImage.poidsLisible(1024 * 1024), '1.0 Mo');
    });
  });
}
