import 'package:material_ui/material_ui.dart';

/// Un texte long replié à quelques lignes, avec « Voir plus » et
/// « Voir moins ».
///
/// Pour la transcription d'un vocal : une fois demandée, elle restait
/// affichée en entier, et celle d'un vocal de trois minutes couvrait l'écran
/// (relevé le 2026-12-04). Le lien n'apparaît que si le texte dépasse.
class TexteRepliable extends StatefulWidget {
  const TexteRepliable(
    this.texte, {
    required this.style,
    required this.styleLien,
    super.key,
    this.lignes = 3,
  });

  final String texte;
  final TextStyle? style;
  final TextStyle? styleLien;
  final int lignes;

  @override
  State<TexteRepliable> createState() => _TexteRepliableState();
}

class _TexteRepliableState extends State<TexteRepliable> {
  bool _deplie = false;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, contraintes) {
          final mesure = TextPainter(
            text: TextSpan(text: widget.texte, style: widget.style),
            maxLines: widget.lignes,
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout(maxWidth: contraintes.maxWidth);
          final depasse = mesure.didExceedMaxLines;
          mesure.dispose();

          final texte = Text(
            widget.texte,
            style: widget.style,
            maxLines: _deplie ? null : widget.lignes,
            overflow: _deplie ? null : TextOverflow.ellipsis,
          );
          if (!depasse) return texte;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              texte,
              Semantics(
                button: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _deplie = !_deplie),
                  // De quoi viser au doigt sans grossir le texte.
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 8),
                    child: Text(
                      _deplie ? 'Voir moins' : 'Voir plus',
                      style: widget.styleLien,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      );
}
