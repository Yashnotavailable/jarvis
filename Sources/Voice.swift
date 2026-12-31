import AVFoundation

/// Speaks replies sentence by sentence while they are still being written.
@MainActor
final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    var onIdle: (() -> Void)?
    /// Recently spoken words, so Jarvis can recognise its own echo in the microphone.
    private(set) var spoken = ""
    var isSpeaking: Bool { queued > 0 }

    private let synthesizer = AVSpeechSynthesizer()
    private let voice: AVSpeechSynthesisVoice?
    private let volume: Float
    private var queued = 0
    private var partial = ""

    init(name: String, silent: Bool = false) {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let best = { (voices: [AVSpeechSynthesisVoice]) in voices.max { $0.quality.rawValue < $1.quality.rawValue } }
        voice = best(all.filter { !name.isEmpty && $0.name.lowercased().hasPrefix(name.lowercased()) })
            ?? best(all.filter { $0.name.hasPrefix("Daniel") })
            ?? AVSpeechSynthesisVoice(language: "en-GB")
        volume = silent ? 0 : 1
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String) {
        let clean = text.replacing(/[*_`#]+/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        if !isSpeaking { spoken = "" }
        spoken += " " + clean
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = voice
        utterance.volume = volume
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.06
        utterance.pitchMultiplier = 0.95
        queued += 1
        log("says: \(clean)")
        synthesizer.speak(utterance)
    }

    /// Add streamed text; whole sentences are spoken as soon as they are complete.
    func stream(_ delta: String) {
        partial += delta
        while let end = partial.firstRange(of: /[.!?:]["')]?\s+|\n+/) {
            let sentence = String(partial[..<end.upperBound])
            partial.removeSubrange(..<end.upperBound)
            say(sentence)
        }
    }

    func flush() { let rest = partial; partial = ""; say(rest) }

    func stop() {
        partial = ""
        queued = 0
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func finished(_ canceled: Bool) {
        guard !canceled, queued > 0 else { return }
        queued -= 1
        if queued == 0 { onIdle?() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.finished(false) }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.finished(true) }
    }
}
