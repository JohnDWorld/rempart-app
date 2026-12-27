import 'dart:async';
import 'dart:io';

import 'package:rempart_app/data/services/base_rempart.dart';
import 'package:sqflite/sqflite.dart';

/// Un stockage sqflite vide, dont les validations peuvent lever ou se figer.
/// La base au-dessus est la vraie (`BaseRempart`, transaction du SDK comprise).
class Stockage implements Database {
  /// Combien des prochaines validations lèvent.
  int pannes = 0;

  /// Tant qu'il n'est pas complété, les validations ne rendent pas la main.
  Completer<void>? gel;

  @override
  Batch batch() => _Lot(this);

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {}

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
  }) async =>
      [];

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async =>
      0;

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async =>
      0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lot implements Batch {
  _Lot(this.stockage);

  final Stockage stockage;

  @override
  void execute(String sql, [List<Object?>? arguments]) {}

  @override
  void insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) {}

  @override
  void delete(String table, {String? where, List<Object?>? whereArgs}) {}

  @override
  Future<List<Object?>> commit({
    bool? exclusive,
    bool? noResult,
    bool? continueOnError,
  }) async {
    await stockage.gel?.future;
    if (stockage.pannes > 0) {
      stockage.pannes--;
      throw Exception('écriture refusée');
    }
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// La base de l'application, ouverte sur [stockage].
Future<BaseRempart> ouvrirBase(Stockage stockage) async {
  final base = BaseRempart(
    'essai',
    dossier: Directory('${Directory.systemTemp.path}/envois-essai'),
    database: stockage,
  );
  await base.open();
  return base;
}
