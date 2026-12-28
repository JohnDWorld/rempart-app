@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/base_rempart.dart';

import 'banc_fil.dart';

// Dans un vrai navigateur (IndexedDB) :
// `flutter test --platform chrome <ce fichier>`.

void main() {
  var essai = 0;
  Future<DatabaseApi> Function() neuf() {
    final nom = 'fil-${DateTime.now().microsecondsSinceEpoch}-${essai++}';
    return () async {
      final base = BaseRempartWeb(nom);
      await base.open();
      return base;
    };
  }

  essaisDuFil(neuf);
  essaisDeReparation(neuf);
}
