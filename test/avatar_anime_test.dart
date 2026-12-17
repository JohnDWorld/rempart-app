import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/core/utils/avatar_anime.dart';

void main() {
  group('lireKitAvatar', () {
    test('garde les expressions connues en mxc', () {
      final kit = lireKitAvatar({
        'neutre': 'mxc://s/a',
        'parle': 'mxc://s/b',
        'reflechit': 'mxc://s/c',
        'travail': 'mxc://s/d',
        'sourire': 'mxc://s/e',
      })!;
      expect(kit['neutre'], Uri.parse('mxc://s/a'));
      expect(kit['travail'], Uri.parse('mxc://s/d'));
      expect(kit.length, 5);
    });

    test('écarte ce qui vient de travers', () {
      final kit = lireKitAvatar({
        'neutre': 'mxc://s/a',
        'parle': 'https://ailleurs.fr/x.png', // pas un média Matrix
        'reflechit': 42,
        'inconnue': 'mxc://s/z', // expression que l'app ne connaît pas
      })!;
      expect(kit.keys, ['neutre']);
    });

    test('garde les boucles vidéo, à côté des expressions', () {
      final kit = lireKitAvatar({
        'neutre': 'mxc://s/a',
        'boucle_reflechit': 'mxc://s/r',
        'boucle_travail': 'mxc://s/t',
        'boucle_repos': 'mxc://s/o',
        'boucle_parle': 'mxc://s/p', // boucle que l'app ne connaît pas
      })!;
      expect(kit[bouclesVideoKit[BoucleAvatar.reflechit]], Uri.parse('mxc://s/r'));
      expect(kit[bouclesVideoKit[BoucleAvatar.travaille]], Uri.parse('mxc://s/t'));
      expect(kit[bouclesVideoKit[BoucleAvatar.repos]], Uri.parse('mxc://s/o'));
      expect(kit.length, 4);
    });

    test('sans neutre, ou illisible, pas de kit', () {
      expect(lireKitAvatar({'parle': 'mxc://s/b'}), isNull);
      expect(lireKitAvatar(null), isNull);
      expect(lireKitAvatar('mxc://s/a'), isNull);
      expect(lireKitAvatar(<String, Object?>{}), isNull);
    });
  });

  group('boucleAvatar', () {
    final t0 = DateTime(2026, 12, 16, 10);
    Duration s(int n) => Duration(seconds: n);

    test('au repos sans rien', () {
      final r = boucleAvatar(maintenant: t0);
      expect(r.boucle, BoucleAvatar.repos);
      expect(r.revoir, isNull);
    });

    test('mon message attend : il réfléchit, puis renonce au bout d une minute',
        () {
      var r = boucleAvatar(
        maintenant: t0.add(s(10)),
        dernierMessage: t0,
      );
      expect(r.boucle, BoucleAvatar.reflechit);
      expect(r.revoir, s(50));
      r = boucleAvatar(
        maintenant: t0.add(s(61)),
        dernierMessage: t0,
      );
      expect(r.boucle, BoucleAvatar.repos);
    });

    test('il écrit : réfléchit 5 s, puis travaille', () {
      var r = boucleAvatar(maintenant: t0.add(s(2)), ecritDepuis: t0);
      expect(r.boucle, BoucleAvatar.reflechit);
      expect(r.revoir, s(3));
      r = boucleAvatar(maintenant: t0.add(s(5)), ecritDepuis: t0);
      expect(r.boucle, BoucleAvatar.travaille);
      expect(r.revoir, isNull);
    });

    test('écrire prime sur sa réponse qui vient d arriver', () {
      final r = boucleAvatar(
        maintenant: t0.add(s(1)),
        ecritDepuis: t0,
        dernierMessage: t0,
        dernierEstDeLui: true,
      );
      expect(r.boucle, BoucleAvatar.reflechit);
    });

    test('sa réponse arrive : il parle 3 s, puis se repose', () {
      var r = boucleAvatar(
        maintenant: t0.add(const Duration(milliseconds: 500)),
        dernierMessage: t0,
        dernierEstDeLui: true,
      );
      expect(r.boucle, BoucleAvatar.parle);
      expect(r.revoir, const Duration(milliseconds: 2500));
      r = boucleAvatar(
        maintenant: t0.add(s(3)),
        dernierMessage: t0,
        dernierEstDeLui: true,
      );
      expect(r.boucle, BoucleAvatar.repos);
    });
  });
}
