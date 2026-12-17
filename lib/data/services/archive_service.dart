import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'preferences_compte.dart';

/// Service pour gérer l'archivage local des conversations
/// Les conversations archivées sont masquées mais l'utilisateur reste membre de la room
///
/// La liste suit le compte sur ses autres appareils ([PreferencesCompte]).
class ArchiveService {
  ArchiveService._();

  static final ArchiveService instance = ArchiveService._();

  SharedPreferences? _prefs;

  /// Initialise le service
  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }

  /// Récupère la liste des IDs de rooms archivées
  Set<String> get archivedRoomIds {
    final list = _prefs?.getStringList(cleArchives) ?? [];
    return list.toSet();
  }

  /// Vérifie si une room est archivée
  bool isArchived(String roomId) {
    return archivedRoomIds.contains(roomId);
  }

  /// Archive une conversation
  Future<void> archiveRoom(String roomId) async {
    final archived = archivedRoomIds..add(roomId);
    await _prefs?.setStringList(cleArchives, archived.toList());
    await PreferencesCompte.instance.modifie(cleArchives);
    debugPrint('ArchiveService: Room $roomId archivée');
  }

  /// Désarchive une conversation
  Future<void> unarchiveRoom(String roomId) async {
    final archived = archivedRoomIds..remove(roomId);
    await _prefs?.setStringList(cleArchives, archived.toList());
    await PreferencesCompte.instance.modifie(cleArchives);
    debugPrint('ArchiveService: Room $roomId désarchivée');
  }

  /// Désarchive toutes les conversations
  Future<void> unarchiveAll() async {
    // Une liste vide, et non une clé effacée : l'effacement ne se
    // distinguerait pas de « jamais archivé », que la fusion ne publie pas.
    await _prefs?.setStringList(cleArchives, const []);
    await PreferencesCompte.instance.modifie(cleArchives);
    debugPrint('ArchiveService: Toutes les rooms désarchivées');
  }

  /// Nombre de conversations archivées
  int get archivedCount => archivedRoomIds.length;
}
