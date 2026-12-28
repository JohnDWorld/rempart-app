// Le SDK remettait en cache ce qu'il venait de lire, par-dessus ce qu'une
// écriture avait posé entre-temps : une lecture du fil pendant une
// synchronisation trouée ranimait l'ancienne liste, et les messages du trou
// ne s'affichaient plus jamais (REMPART-115). Le web a son propre fichier.

import 'package:flutter_test/flutter_test.dart';
import 'package:rempart_app/data/services/base_rempart.dart';
import 'package:sqflite/sqflite.dart';

import 'banc_fil.dart';
import 'banc_stockage.dart';

/// Un stockage qui garde vraiment les valeurs, et répond dans l'ordre reçu.
class Plein extends Stockage {
  final tables = <String, Map<Object?, Object?>>{};
  Map<Object?, Object?> t(String n) => tables.putIfAbsent(n, () => {});
  int validations = 0;

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    // La valeur est celle du moment de la demande, comme sur une base.
    final lignes = [
      for (final e in t(table).entries)
        if (whereArgs == null || whereArgs.contains(e.key))
          {'k': e.key, 'v': e.value},
    ];
    await Future<void>.delayed(Duration.zero);
    return lignes;
  }

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    t(table)[values['k']] = values['v'];
    return 1;
  }

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async {
    t(table).remove(whereArgs?.first);
    return 1;
  }

  @override
  Batch batch() => _Lot(this);

  @override
  Future<void> close() async {}
}

class _Lot implements Batch {
  _Lot(this.s);
  final Plein s;
  final ops = <void Function()>[];

  @override
  void execute(String sql, [List<Object?>? arguments]) {}

  @override
  void insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) =>
      ops.add(() => s.t(table)[values['k']] = values['v']);

  @override
  void delete(String table, {String? where, List<Object?>? whereArgs}) =>
      ops.add(() => s.t(table).remove(whereArgs?.first));

  @override
  Future<List<Object?>> commit({
    bool? exclusive,
    bool? noResult,
    bool? continueOnError,
  }) async {
    s.validations++;
    for (final op in ops) {
      op();
    }
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<BaseRempart> Function() neuf() {
    final stockage = Plein();
    return () => ouvrirBase(stockage);
  }

  essaisDuFil(neuf);
  essaisDeReparation(neuf);

  test('une écriture dans une écriture n’en fait qu’une', () async {
    final stockage = Plein();
    final base = await ouvrirBase(stockage);
    final avant = stockage.validations;
    await base.transaction(() => base.transaction(() async {}));
    expect(stockage.validations, avant + 1);
  });
}
