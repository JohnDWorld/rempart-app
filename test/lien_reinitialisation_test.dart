import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/lien_contact_entrant.dart';

/// Supabase écoute les liens entrants pour « mot de passe oublié ». Un second
/// abonnement au canal natif lui prenait tous les liens (REMPART-124).
void main() {
  // Le premier essai ne voit que `ecouter` : un abonnement écrit ailleurs
  // reprendrait le canal de la même façon.
  test("aucun second abonnement au canal natif des liens dans l'application",
      () {
    final fautifs = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            RegExp(r'\.(all)?[sS]tringLinkStream|com\.llfbandit\.app_links')
                .hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(fautifs, isEmpty);
  });

  testWidgets('écouter les liens de contact ne prive pas Supabase des siens',
      (tester) async {
    MockStreamHandlerEventSink? canal;
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('com.llfbandit.app_links/events'),
      MockStreamHandler.inline(
        onListen: (_, sink) {
          canal = sink;
        },
      ),
    );

    // Comme `supabase_flutter`, qui s'abonne le premier.
    final recus = <Uri>[];
    AppLinks().uriLinkStream.listen(recus.add);
    await tester.pump();
    LienContactEntrant.instance.ecouter(AppLinks());
    await tester.pump();

    canal!.success('fr.rempart-messenger.app://reset-callback?code=x');
    await tester.pump();

    expect(recus, hasLength(1));
  });
}
