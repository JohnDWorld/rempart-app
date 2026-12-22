import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

/// Code QR noir sur blanc, dessiné à partir du paquet `qr`.
///
/// Remplace `qr_flutter`, sans version depuis 2023, qui retenait `qr` en 3.x.
/// Les modules ont une taille entière, centrés dans le carré : pas de filet
/// clair entre deux modules voisins, qui gênerait la lecture.
class CodeQr extends StatelessWidget {
  const CodeQr(this.donnees, {super.key, this.taille = 240});

  final String donnees;

  /// Côté du carré, marge blanche comprise.
  final double taille;

  @override
  Widget build(BuildContext context) {
    final image = QrImage(
      QrCode(
        payload: QrPayload.fromString(donnees),
        errorCorrectLevel: QrErrorCorrectLevel.low,
      ),
    );
    return Semantics(
      label: 'Code QR',
      image: true,
      child: Container(
        width: taille,
        height: taille,
        color: Colors.white,
        padding: const EdgeInsets.all(10),
        child: CustomPaint(painter: _Modules(image)),
      ),
    );
  }
}

class _Modules extends CustomPainter {
  _Modules(this.image);

  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final cote = (size.shortestSide / n).floorToDouble();
    final decalage = Offset(
      ((size.width - cote * n) / 2).floorToDouble(),
      ((size.height - cote * n) / 2).floorToDouble(),
    );
    final chemin = Path();
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (image.isDark(y, x)) {
          chemin.addRect(
            Rect.fromLTWH(x * cote, y * cote, cote, cote).shift(decalage),
          );
        }
      }
    }
    canvas.drawPath(chemin, Paint()..color = Colors.black);
  }

  @override
  bool shouldRepaint(_Modules ancien) => ancien.image != image;
}
