import AVFoundation
import Foundation

@MainActor
final class SpeechPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = SpeechPlayer()

    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?

    private override init() {
        super.init()
    }

    func speakOffline(text: String, lang: String, rate: Double) {
        stop()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let utterance = AVSpeechUtterance(string: trimmed)
        if let mapped = Self.speechLanguageCode(for: lang) {
            utterance.voice = AVSpeechSynthesisVoice(language: mapped)
        }

        let effectiveRate = rate > 0 ? min(max(rate, 0.5), 2.0) : 1.0
        let rawSpeechRate = AVSpeechUtteranceDefaultSpeechRate * Float(effectiveRate)
        utterance.rate = min(max(rawSpeechRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)

        synthesizer.speak(utterance)
    }

    func playAudioData(_ data: Data) throws {
        stop()
        guard !data.isEmpty else { return }
        let player = try AVAudioPlayer(data: data)
        player.delegate = self
        audioPlayer = player
        player.prepareToPlay()
        player.play()
    }

    func stop() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        audioPlayer?.stop()
        audioPlayer = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.audioPlayer === player else { return }
            self.audioPlayer = nil
        }
    }

    nonisolated static func speechLanguageCode(for lang: String) -> String? {
        let trimmed = lang.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "auto" {
            return nil
        }
        switch trimmed {
        case "zh-Hans", "zh":
            return "zh-CN"
        case "zh-Hant":
            return "zh-TW"
        case "en":
            return "en-US"
        case "ja":
            return "ja-JP"
        case "ko":
            return "ko-KR"
        case "fr":
            return "fr-FR"
        case "de":
            return "de-DE"
        case "es":
            return "es-ES"
        case "ru":
            return "ru-RU"
        default:
            return trimmed
        }
    }
}
