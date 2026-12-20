// Ce qu'un gestionnaire de mots de passe en extension écrit dans les champs de
// connexion, sur le web seulement : `package:web` ne se compile pas pour
// Android ni iOS.

export 'remplissage_externe_io.dart'
    if (dart.library.js_interop) 'remplissage_externe_web.dart';
