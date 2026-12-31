import AVFoundation
import Speech

/// Continuous on-device transcription. `text` is everything heard since the last `discard()`.
@MainActor
final class Ears {
    private(set) var text = ""
    private(set) var lastChange = Date()
    var onChange: (() -> Void)?
    var onProblem: ((String) -> Void)?

    private let trace = ProcessInfo.processInfo.environment["JARVIS_TRACE"] != nil
    private let locale: String
    private var engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var feeder: Feeder?
    private var finals: [String] = []
    private var volatile = ""
    private var cut = 0.0
    private var flushedAt = 0.0        // audio position up to which every word has been delivered
    private var flushing = false
    private var observer: NSObjectProtocol?

    init(locale: String) { self.locale = locale }

    /// Listens to the microphone, or to an audio file played in real time (used for testing).
    func start(file: URL? = nil) async throws {
        let wanted = Locale(identifier: locale.isEmpty ? Locale.current.identifier : locale)
        var match = await SpeechTranscriber.supportedLocale(equivalentTo: wanted)
        if match?.language.languageCode?.identifier != "en" { match = Locale(identifier: "en_US") }
        let transcriber = SpeechTranscriber(locale: match!, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure("No speech model is available for \(match!.identifier).")
        }
        log("ears: \(match!.identifier)")

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = ["Jarvis"]
        try await analyzer.setContext(context)
        let feeder = Feeder(format: format)
        self.analyzer = analyzer
        self.feeder = feeder
        finals = []; volatile = ""; text = ""; cut = 0; flushedAt = 0; flushing = false

        Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    self?.receive(String(result.text.characters), start: result.range.start.seconds, final: result.isFinal)
                }
            } catch { self?.onProblem?("Speech recognition stopped: \(error.localizedDescription)") }
        }
        try await analyzer.start(inputSequence: feeder.stream)

        if let file { try play(file, into: feeder) } else {
            try startMicrophone(feeder)
            // Plugging in headphones changes the audio hardware and stops the engine.
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard let self, let feeder = self.feeder, !self.engine.isRunning else { return }
                    do { try self.startMicrophone(feeder) }
                    catch { self.onProblem?("The microphone stopped: \(error.localizedDescription)") }
                }
            }
        }
    }

    /// True when the speaker has stopped and all their words have arrived.
    /// The recogniser delivers words in bursts, so a gap in the text alone doesn't mean they've finished.
    var isSettled: Bool {
        guard let feeder else { return false }
        return !flushing && feeder.lastVoice <= flushedAt && Date().timeIntervalSince(lastChange) > 0.15
    }

    /// Call often. Once the room goes quiet, asks the recogniser for everything it is still holding.
    func update(pause: Double) {
        guard let feeder, let analyzer, !flushing, feeder.lastVoice > flushedAt else { return }
        let now = feeder.seconds
        // The second test covers rooms with constant noise, where the sound never drops.
        let stuck = !text.isEmpty && Date().timeIntervalSince(lastChange) > 3
        guard now - feeder.lastVoice > pause || stuck else { return }
        flushing = true
        if trace { log("flush at \(now), voice \(feeder.lastVoice)") }
        Task {
            try? await analyzer.finalize(through: CMTime(seconds: now, preferredTimescale: 16000))
            self.flushedAt = stuck ? max(now, feeder.lastVoice) : now
            self.flushing = false
        }
    }

    /// Forget everything heard up to this moment.
    func discard() {
        finals = []; volatile = ""; text = ""
        lastChange = Date()
        guard let feeder, let analyzer else { return }
        cut = feeder.seconds
        let time = CMTime(seconds: cut, preferredTimescale: 16000)
        Task { try? await analyzer.finalize(through: time) }
    }

    private func receive(_ heard: String, start: Double, final: Bool) {
        if trace { log("raw \(final ? "final" : "part") from \(start) cut \(cut) now \(feeder?.seconds ?? 0): \(heard)") }
        guard start >= cut - 0.05 else { return }
        // Background noise can come through as lone punctuation.
        let heard = heard.contains(where: { $0.isLetter || $0.isNumber })
            ? String(heard.drop { !$0.isLetter && !$0.isNumber }) : ""
        if final {
            // The final version sometimes loses words the live version had; keep whichever is more complete.
            let best = Phrase.words(heard).count < Phrase.words(volatile).count ? volatile : heard
            if !best.isEmpty { finals.append(best) }
            volatile = ""
        } else { volatile = heard }
        let new = (finals + [volatile]).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard new != text else { return }
        text = new
        lastChange = Date()
        onChange?()
    }

    private func startMicrophone(_ feeder: Feeder) throws {
        engine.stop()
        engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure("I can't find a microphone.") }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in feeder.feed(buffer) }
        engine.prepare()
        try engine.start()
    }

    private func play(_ url: URL, into feeder: Feeder) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(format.sampleRate / 10)
        Thread.detachNewThread {
            let begin = Date()
            var sent = 0.0
            while true {
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk)!
                if file.framePosition < file.length { try? file.read(into: buffer, frameCount: chunk) }
                if buffer.frameLength == 0 {   // silence after the file ends
                    buffer.frameLength = chunk
                    for c in 0..<Int(format.channelCount) { memset(buffer.floatChannelData![c], 0, Int(chunk) * 4) }
                }
                feeder.feed(buffer)
                sent += Double(buffer.frameLength) / format.sampleRate
                Thread.sleep(forTimeInterval: max(0, sent - Date().timeIntervalSince(begin)))
            }
        }
    }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Converts incoming audio to the format the recogniser wants and keeps count of how much was sent.
final class Feeder: @unchecked Sendable {
    let stream: AsyncStream<AnalyzerInput>
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?
    private var frames: Int64 = 0
    private var voiceFrames: Int64 = 0
    private var floor: Float = -50         // background noise level, in decibels
    private let lock = NSLock()

    init(format: AVAudioFormat) {
        self.format = format
        (stream, continuation) = AsyncStream.makeStream()
    }

    var seconds: Double { lock.withLock { Double(frames) / format.sampleRate } }

    /// Audio position where sound clearly above the background was last heard.
    var lastVoice: Double { lock.withLock { Double(voiceFrames) / format.sampleRate } }

    private func loudness(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return -100 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i * buffer.stride] * samples[i * buffer.stride] }
        return 10 * log10(sum / Float(buffer.frameLength) + 1e-10)
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        if converter == nil || converter!.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
        }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 32
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard out.frameLength > 0 else { return }
        let level = loudness(buffer)
        let length = Double(buffer.frameLength) / buffer.format.sampleRate
        // Follow drops at once and rises slowly (3 dB a second), so speech doesn't become the background.
        floor = max(-65, level < floor ? level : min(level, floor + Float(3 * length)))
        lock.withLock {
            frames += Int64(out.frameLength)
            if level > floor + 9 { voiceFrames = frames }
        }
        continuation.yield(AnalyzerInput(buffer: out))
    }
}
