import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';

import 'banc_stockage.dart';

/// Le SDK écrit dans la base le `prev_batch` de CHAQUE synchronisation, donc un
/// jeton récent : après un redémarrage, l'historique se redemandait depuis le
/// bas du fil, et le serveur ne rendait que des messages déjà connus, page
/// après page (REMPART-111). La mémoire, elle, ne le remplace que s'il y a un
/// trou ; la base doit faire de même.
void main() {
  test('seul un trou dans la synchronisation déplace le jeton', () async {
    final base = await ouvrirBase(Stockage());
    final client = Client('essai', database: base);
    final salon = RoomId('!salon:serveur');

    Future<String?> apres(String jeton, {bool trou = false}) async {
      await base.transaction(
        () => base.storeRoomUpdate(
          salon,
          JoinedRoomUpdate(
            timeline: TimelineUpdate(
              prevBatch: jeton,
              limited: trou,
              events: [],
            ),
          ),
          null,
          client,
        ),
      );
      return (await base.getSingleRoom(client, salon))!.prev_batch;
    }

    expect(await apres('premier'), 'premier');
    expect(await apres('recent'), 'premier');
    expect(await apres('apres-le-trou', trou: true), 'apres-le-trou');
    // La remontée de l'historique le recule elle-même.
    await base.setRoomPrevBatch('plus-ancien', salon, client);
    expect(await apres('encore-plus-recent'), 'plus-ancien');
    // Parti puis revenu : le jeton d'avant le départ ne vaut plus.
    await base.transaction(
      () => base.storeRoomUpdate(
        salon,
        LeftRoomUpdate(),
        null,
        client,
      ),
    );
    expect(await apres('au-retour'), 'au-retour');
  });
}
