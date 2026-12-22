import Foundation
import Speech

/// Transcription d'un vocal, sur l'iPhone seulement. Jumeau de
/// `Transcription.kt` : même canal (`rempart/transcription`), mêmes méthodes,
/// mêmes codes d'erreur, que `messageDEchec` traduit côté Dart.
///
/// `requiresOnDeviceRecognition` est la seule raison de ce choix : sans lui,
/// le reconnaisseur d'Apple enverrait le son à ses serveurs. Il lit le M4A du
/// vocal tel quel, rien à décoder ni à cadencer ici, à la différence
/// d'Android.
enum Transcription {
  enum Echec: Error {
    /// Pas de reconnaissance sur l'appareil pour cette langue (modèle absent,
    /// dictée désactivée, ou iPhone trop ancien).
    case indisponible
    /// L'utilisateur a refusé la reconnaissance vocale à Rempart.
    case autorisation
    case reconnaissance(String)

    var code: String {
      switch self {
      case .indisponible: return "indisponible"
      case .autorisation: return "autorisation"
      case .reconnaissance: return "reconnaissance"
      }
    }

    var message: String? {
      if case .reconnaissance(let message) = self { return message }
      return nil
    }
  }

  /// L'iPhone sait-il transcrire [langue] sans rien envoyer ? Faux aussi si
  /// l'utilisateur a refusé la reconnaissance vocale : le bouton
  /// « Transcrire » ne mènerait qu'à un refus.
  static func disponible(langue: String) -> Bool {
    switch SFSpeechRecognizer.authorizationStatus() {
    case .denied, .restricted: return false
    default: break
    }
    return SFSpeechRecognizer(locale: Locale(identifier: langue))?
      .supportsOnDeviceRecognition ?? false
  }

  /// Le texte du vocal [chemin], vide si aucune parole n'a été reconnue.
  static func transcrire(chemin: String, langue: String) async throws -> String {
    guard await autoriser() else { throw Echec.autorisation }
    // Pas `isAvailable` : il vaut faux juste après la création du
    // reconnaisseur, et le premier appui échouait alors à tort ; il dit
    // surtout si le réseau répond, ce qui ne concerne pas l'appareil.
    guard let reconnaisseur = SFSpeechRecognizer(locale: Locale(identifier: langue)),
          reconnaisseur.supportsOnDeviceRecognition
    else { throw Echec.indisponible }

    let demande = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: chemin))
    demande.requiresOnDeviceRecognition = true
    demande.shouldReportPartialResults = false
    demande.taskHint = .dictation
    // iOS 16 est le minimum depuis le 2026-12-10 : la ponctuation est sûre.
    demande.addsPunctuation = true

    let unique = UneFois()
    return try await withCheckedThrowingContinuation { suite in
      _ = reconnaisseur.recognitionTask(with: demande) { resultat, erreur in
        // Le reconnaisseur reste retenu par cette fermeture jusqu'à la fin :
        // libéré avant, il annulerait la tâche.
        _ = reconnaisseur
        if let resultat, resultat.isFinal {
          unique.faire { suite.resume(returning: resultat.bestTranscription.formattedString) }
        } else if let erreur = erreur as NSError? {
          NSLog("Transcription : \(erreur.domain) \(erreur.code) \(erreur.localizedDescription)")
          unique.faire {
            // Un vocal sans parole n'est pas une panne, l'écran dit
            // « Aucune parole reconnue ». Le reconnaisseur le signale par
            // 1110 (« No speech detected ») ou 203 (« Retry », rendu sur un
            // silence de 3 s à l'essai).
            if erreur.domain == "kAFAssistantErrorDomain" && [203, 1110].contains(erreur.code) {
              suite.resume(returning: "")
            } else {
              suite.resume(throwing: Echec.reconnaissance(erreur.localizedDescription))
            }
          }
        }
      }
    }
  }

  /// Demande l'autorisation la première fois ; ensuite, rend la réponse
  /// donnée.
  private static func autoriser() async -> Bool {
    switch SFSpeechRecognizer.authorizationStatus() {
    case .authorized:
      return true
    case .notDetermined:
      return await withCheckedContinuation { suite in
        SFSpeechRecognizer.requestAuthorization { statut in
          suite.resume(returning: statut == .authorized)
        }
      }
    default:
      return false
    }
  }

  /// Le reconnaisseur peut rappeler plus d'une fois (un résultat final puis
  /// une erreur de fin) : la suite, elle, ne se reprend qu'une fois.
  private final class UneFois: @unchecked Sendable {
    private let verrou = NSLock()
    private var fait = false

    func faire(_ action: () -> Void) {
      verrou.lock()
      defer { verrou.unlock() }
      guard !fait else { return }
      fait = true
      action()
    }
  }
}
