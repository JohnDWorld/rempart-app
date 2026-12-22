import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';
import 'package:rempart_app/presentation/widgets/common/code_qr.dart';

/// Chaque module dessiné doit tomber à sa place, de la bonne couleur : un
/// décalage ou une échelle fausse donnerait un code qu'aucun lecteur ne lit.
void main() {
  for (final donnees in [
    'https://app.rempart-messenger.fr/contact/marie.d',
    // Taille d'un QR d'appairage : identifiant et secret en JSON.
    '{"v":1,"id":"${'a' * 32}","s":"${'B' * 43}"}',
  ]) {
    testWidgets('modules à leur place (${donnees.length} caractères)',
        (tester) async {
      final cle = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(key: cle, child: CodeQr(donnees)),
          ),
        ),
      );
      final limite =
          cle.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final octets = (await tester.runAsync(() async {
        final image = await limite.toImage();
        return image.toByteData();
      }))!;

      final qr = QrImage(
        QrCode(
          payload: QrPayload.fromString(donnees),
          errorCorrectLevel: QrErrorCorrectLevel.low,
        ),
      );
      final n = qr.moduleCount;
      final cote = (220 / n).floorToDouble();
      final marge = 10 + ((220 - cote * n) / 2).floorToDouble();
      for (var y = 0; y < n; y++) {
        for (var x = 0; x < n; x++) {
          final px = (marge + (x + 0.5) * cote).floor();
          final py = (marge + (y + 0.5) * cote).floor();
          final rouge = octets.getUint8((py * 240 + px) * 4);
          expect(rouge < 128, qr.isDark(y, x), reason: 'module ($x, $y)');
        }
      }
      // La marge blanche reste blanche.
      expect(octets.getUint8(0), 255);
    });
  }
}
