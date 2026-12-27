import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/core/utils/brouillon.dart';
import 'package:rempart_app/data/services/brouillons.dart';
import 'package:rempart_app/data/services/partage_entrant.dart';
import 'package:rempart_app/presentation/widgets/chat/message_input.dart';

import 'banc_conversation.dart';

class _Service extends ServiceFactice {
  _Service(super.client);

  @override
  Future<String?> sendFile({
    required String roomId,
    required MatrixFile file,
    String? caption,
    String? albumId,
    void Function(int envoyes, int total)? progression,
  }) async =>
      throw Exception('refusé avant tout envoi');
}

void main() {
  testWidgets('un envoi qui échoue rend le texte devenu légende',
      (tester) async {
    final dossier = Directory.systemTemp.createTempSync();
    addTearDown(() => dossier.deleteSync(recursive: true));
    final fichier = File('${dossier.path}/a.txt')..writeAsStringSync('a');
    final client = clientFactice();
    final salon = SalonFactice(client);
    Brouillons.instance.definir(
      salon.id,
      const Brouillon(texte: 'un long message commencé'),
    );

    await ouvrirConversation(
      tester,
      service: _Service(client),
      salon: salon,
      partage: Partage(
        fichiers: [FichierPartage(chemin: fichier.path, nom: 'a.txt')],
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(
          const Duration(milliseconds: 200),
        ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Envoyer'));
    await tester.pumpAndSettle();

    final barre = tester.widget<MessageInput>(find.byType(MessageInput));
    expect(barre.controleur!.text, 'un long message commencé');
    await tester.pump(const Duration(seconds: 5));
  });
}
