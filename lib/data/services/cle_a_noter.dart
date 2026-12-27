import 'package:shared_preferences/shared_preferences.dart';

/// Une clé de récupération créée et que l'utilisateur n'a pas confirmé avoir
/// sauvegardée. Elle ne vit qu'en mémoire : application tuée ou déconnexion
/// avant de l'avoir montrée, elle est perdue, et rien ne le disait
/// (REMPART-102). On ne garde que le fait et le compte, jamais la clé.
class CleANoter {
  static const _reglage = 'cle_recuperation_a_noter';

  static Future<void> marquer(String? mxid) async {
    if (mxid == null) return;
    await (await SharedPreferences.getInstance()).setString(_reglage, mxid);
  }

  static Future<void> effacer() async =>
      (await SharedPreferences.getInstance()).remove(_reglage);

  static Future<bool> pour(String? mxid) async =>
      mxid != null &&
      (await SharedPreferences.getInstance()).getString(_reglage) == mxid;
}
