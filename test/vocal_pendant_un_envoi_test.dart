import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/enregistreur_vocal.dart';
import 'package:rempart_app/presentation/widgets/chat/message_input.dart';

import 'banc_conversation.dart';

class _Service extends ServiceFactice {
  _Service(super.client);

  int vocaux = 0;

  @override
  Future<String?> envoyerVocal({
    required String roomId,
    required Uint8List octets,
    required int secondes,
    List<int> formeOnde = const [],
    String mimeType = 'audio/mp4',
    String nom = 'message vocal.m4a',
  }) async {
    vocaux++;
    // Le téléversement dure : le second vocal part pendant qu'il court.
    return Completer<String?>().future;
  }
}

void main() {
  testWidgets('un vocal parti pendant un autre envoi n’est pas jeté',
      (tester) async {
    final client = clientFactice();
    final service = _Service(client);
    await ouvrirConversation(
      tester,
      service: service,
      salon: SalonFactice(client),
    );
    final barre = tester.widget<MessageInput>(find.byType(MessageInput));
    final vocal = VocalEnregistre(
      octets: Uint8List(2000),
      secondes: 3,
      formeOnde: const [],
      mimeType: 'audio/mp4',
      nom: 'vocal.m4a',
    );

    barre.onVocal!(vocal);
    barre.onVocal!(vocal);
    await tester.pump();

    expect(service.vocaux, 2);
  });
}
