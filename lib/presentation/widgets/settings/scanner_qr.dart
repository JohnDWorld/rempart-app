import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Scanne un QR **textuel**, celui de l'appairage.
///
/// Rend `null` si l'utilisateur renonce.
Future<String?> scannerTexteQr(
  BuildContext context, {
  required String titre,
  required String consigne,
  bool Function(String)? accepter,
}) {
  return Navigator.of(context).push<String>(
    MaterialPageRoute(
      builder: (context) => _EcranScanTexte(
        titre: titre,
        consigne: consigne,
        accepter: accepter,
      ),
    ),
  );
}

class _EcranScanTexte extends StatefulWidget {
  const _EcranScanTexte({
    required this.titre,
    required this.consigne,
    this.accepter,
  });

  final String titre;
  final String consigne;
  final bool Function(String)? accepter;

  @override
  State<_EcranScanTexte> createState() => _EcranScanTexteState();
}

class _EcranScanTexteState extends State<_EcranScanTexte> {
  final _controleur = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _rendu = false;

  @override
  void dispose() {
    unawaited(_controleur.dispose());
    super.dispose();
  }

  void _surDetection(BarcodeCapture capture) {
    if (_rendu) return;
    for (final code in capture.barcodes) {
      final texte = code.displayValue ?? code.rawValue;
      if (texte == null || texte.isEmpty) continue;
      // Un QR du monde extérieur (une affiche, un menu) ne doit pas remonter :
      // l'appelant dirait alors une erreur qui n'apprendrait rien.
      if (widget.accepter != null && !widget.accepter!(texte)) continue;
      _rendu = true;
      Navigator.of(context).pop(texte);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.titre)),
      body: Stack(
        children: [
          MobileScanner(controller: _controleur, onDetect: _surDetection),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              color: Colors.black54,
              padding: const EdgeInsets.all(20),
              child: Text(
                widget.consigne,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
