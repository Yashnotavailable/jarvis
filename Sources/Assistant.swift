import AppKit
import AVFoundation
import Observation

/// The conversation: wait for the name, listen, think or act, speak, then listen for a follow-up.
@MainActor @Observable
final class Assistant {
    enum State: String { case starting, standby, listening, thinking, speaking, confirming, muted, problem }

    private(set) var state = State.starting { didSet { if state != oldValue { log("state: \(state.rawValue)") } } }
    private(set) var heard = ""
    private(set) var reply = ""
    private(set) var hotkeyWorks = false
    var hotkeyName: String { config.hotkey.split(separator: "+").map { $0.capitalized }.joined(separator: "-") }

    @ObservationIgnored let tools = Tools()
    @ObservationIgnored private let config: Config
    @ObservationIgnored private let voice: Voice
    @ObservationIgnored private let ears: Ears
    @ObservationIgnored private let brain: Brain
    @ObservationIgnored private var server: ToolServer?
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var since = Date()                 // when the current listening window opened
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var asking = false                 // the confirmation question is still being spoken
    @ObservationIgnored private var announcements: [String] = []

    private let pause = 0.8          // silence that ends a command
    private let followUp = 7.0       // seconds to keep listening without the name

    init(config: Config = .load(), silent: Bool = false) {
        self.config = config
        Self.removeOldSockets()
        let socket = Config.folder.appendingPathComponent("bridge-\(getpid()).sock").path
        voice = Voice(name: config.voice, silent: silent)
        ears = Ears(locale: config.locale)
        brain = Brain(config: config, socket: socket)
        tools.confirm = { [unowned self] in await self.confirm($0) }
        tools.announce = { [unowned self] in self.announcements.append($0) }
        do {
            server = try ToolServer(path: socket) { [unowned self] name, args in
                guard self.brain.mayAct else { return ("Cancelled by the user.", true) }
                return await self.tools.call(name, args)
            }
        } catch { log(error.localizedDescription) }
        brain.onText = { [unowned self] text in
            self.reply += text
            self.voice.stream(text)
            if self.voice.isSpeaking, self.state == .thinking { self.state = .speaking }
        }
        brain.onDone = { [unowned self] problem in
            if let problem { self.reply = problem; self.voice.say(problem) } else { self.voice.flush() }
            if self.voice.isSpeaking { self.state = .speaking } else { self.listen() }
        }
        voice.onIdle = { [unowned self] in self.finishedSpeaking() }
        ears.onProblem = { [unowned self] in self.fail($0) }
    }

    /// A forced quit leaves its connection file behind. Remove those whose process is gone.
    private static func removeOldSockets() {
        for file in (try? FileManager.default.contentsOfDirectory(at: Config.folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let m = file.lastPathComponent.wholeMatch(of: /bridge-(\d+)\.sock/), let pid = pid_t(m.1),
                  kill(pid, 0) != 0, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Fills in the window for the README picture.
    func pose() { state = .speaking; heard = "What's the weather in Mumbai?"; reply = "It's clear and about 25 degrees in Mumbai right now, boss." }

    func start(file: URL? = nil) async {
        do {
            if file == nil, !(await AVCaptureDevice.requestAccess(for: .audio)) {
                throw Failure("Microphone access is off. Turn it on in System Settings, Privacy & Security, Microphone, then reopen me.")
            }
            try await ears.start(file: file)
        } catch { return fail(error.localizedDescription) }
        clock = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.tick() }
        }
        brain.warmUp()
        if file == nil, !config.hotkey.isEmpty {
            hotkeyWorks = Hotkey.register(config.hotkey) { [weak self] in self?.toggleKey() }
            if !hotkeyWorks { log("hotkey \(config.hotkey) can't be used") }
        }
        speak("At your service, \(config.address).")
    }

    /// The shortcut starts listening right away, no name needed; pressed again it turns the microphone off.
    func toggleKey() {
        switch state {
        case .starting, .problem: return
        case .muted, .standby:
            NSSound(named: "Tink")?.play()
            listen()
        default:
            NSSound(named: "Pop")?.play()
            silence()
            state = .muted
        }
    }

    func toggleMute() {
        if state == .muted { listen() } else {
            silence()
            state = .muted
        }
    }

    func shutdown() { brain.quit(); unlink(Config.folder.appendingPathComponent("bridge-\(getpid()).sock").path) }

    // MARK: Turn taking

    private func tick() {
        ears.update(pause: pause)
        let words = ears.text
        let quiet = Date().timeIntervalSince(ears.lastChange)
        let named = Phrase.afterName(words)

        switch state {
        case .starting, .problem: break

        case .muted:
            if !words.isEmpty { ears.discard() }

        case .standby:
            if named != nil { since = Date(); state = .listening; return tick() }
            if !announcements.isEmpty { return speak(announcements.removeFirst()) }
            if !words.isEmpty, quiet > 2 { ears.discard() }      // not for us; forget it

        case .listening:
            let command = named ?? words
            heard = command
            if words.isEmpty {
                if !announcements.isEmpty { return speak(announcements.removeFirst()) }
                if Date().timeIntervalSince(since) > followUp { heard = ""; state = .standby }
            } else if ears.isSettled {
                ears.discard()
                if command.contains(where: \.isLetter) || command.contains(where: \.isNumber) { obey(command) }
                else { speak("Yes, \(config.address)?") }
            }

        case .thinking, .speaking:
            // Interrupt by name, or by saying "stop". Words Jarvis is saying itself don't count.
            let echo = Phrase.words(voice.spoken)
            let byName = named != nil && !echo.contains("jarvis")
            let byStop = Phrase.isStop(words) && !echo.contains("stop")
            if byName || byStop {
                log("interrupted")
                silence()
                since = Date()
                state = .listening
            }

        case .confirming:
            guard !asking else { return }
            heard = words
            if !words.isEmpty, ears.isSettled {
                let yes = Phrase.isYes(words)
                ears.discard()
                settle(yes)
            } else if words.isEmpty, Date().timeIntervalSince(since) > 10 { settle(false) }
        }
    }

    private func obey(_ command: String) {
        log("heard: \(command)")
        heard = command
        reply = ""
        if Phrase.isStop(command) { state = .standby; return }
        if let quick = Phrase.quick(command) {
            state = .thinking
            Task {
                let out = quick.tool == "clock" ? (text: "It's \(Date().formatted(date: .omitted, time: .shortened)).", failed: false)
                                               : await tools.call(quick.tool, quick.args)
                guard state == .thinking else { return }
                // An app name we got wrong is worth a second opinion.
                if out.failed, quick.tool == "open_app" || quick.tool == "click",
                   !out.text.contains("did not confirm"), !out.text.contains("permission") { brain.ask(command); return }
                brain.note("the user said \"\(command)\" and the result was \"\(out.text)\"")
                speak(out.text)
            }
            return
        }
        state = .thinking
        brain.ask(command)
    }

    private func speak(_ text: String) {
        reply = text
        state = .speaking
        voice.say(text)
        if !voice.isSpeaking { listen() }
    }

    private func finishedSpeaking() {
        if asking {
            asking = false
            since = Date()
            ears.discard()                 // our own question must not count as the answer
        } else if brain.busy {
            if state == .speaking { state = .thinking }
        } else if state == .speaking { listen() }
    }

    private func listen() {
        ears.discard()
        heard = ""
        since = Date()
        state = .listening
    }

    /// Stop talking, stop thinking, and decline anything waiting for a yes.
    private func silence() {
        voice.stop()
        brain.cancel()
        asking = false
        answer?.resume(returning: false)
        answer = nil
    }

    private func fail(_ message: String) {
        log("problem: \(message)")
        silence()
        reply = message
        state = .problem
        voice.say(message)
    }

    // MARK: Confirmation. Only a clear spoken yes counts.

    private func confirm(_ question: String) async -> Bool {
        guard answer == nil, state == .thinking || state == .speaking else { return false }
        voice.flush()
        return await withCheckedContinuation { continuation in
            answer = continuation
            asking = true
            reply = question
            state = .confirming
            voice.say(question)
        }
    }

    private func settle(_ yes: Bool) {
        log("confirmed: \(yes) (heard \"\(heard)\")")
        let waiting = answer
        answer = nil
        state = .thinking
        waiting?.resume(returning: yes)
    }
}

/// Small, predictable language rules that don't need Claude.
enum Phrase {
    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }

    /// The text after the last "Jarvis", or nil if the name wasn't said.
    static func afterName(_ text: String) -> String? {
        guard let last = text.matches(of: /(?i)\bj[ae]rvis\b[,.!?]*/).last else { return nil }
        let after = String(text[last.range.upperBound...]).trimmingCharacters(in: .whitespaces)
        if !after.isEmpty { return after }
        // "What time is it, Jarvis?" puts the name last.
        let before = text[..<last.range.lowerBound].split(whereSeparator: { ".!?".contains($0) }).last.map(String.init) ?? ""
        let trimmed = before.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        return ["hey", "hi", "hello", "ok", "okay", "yo"].contains(trimmed.lowercased()) ? "" : trimmed
    }

    static func isStop(_ text: String) -> Bool {
        let said = words(text).filter { !["jarvis", "jar", "jarv", "jervis", "please", "ok", "okay"].contains($0) }.joined(separator: " ")
        return ["stop", "stop it", "stop talking", "cancel", "cancel that", "never mind", "nevermind", "be quiet", "quiet", "shut up",
                "go to sleep", "that's all", "that is all", "nothing"].contains(said)
    }

    static func isYes(_ text: String) -> Bool {
        let said = words(text)
        let no: Set = ["no", "nope", "nah", "not", "don't", "never", "stop", "cancel", "wait"]
        if said.contains(where: no.contains) { return false }
        let yes: Set = ["yes", "yeah", "yep", "yup", "sure", "confirm", "confirmed", "affirmative", "absolutely"]
        let phrase = said.joined(separator: " ")
        return said.count <= 6 && (said.contains(where: yes.contains) || ["do it", "go ahead", "please do", "go for it", "of course"].contains(where: phrase.contains))
    }

    /// Everyday commands that run instantly, even offline.
    static func quick(_ text: String) -> (tool: String, args: [String: Any])? {
        let said = words(text).filter { $0 != "please" && $0 != "jarvis" }.joined(separator: " ")
        if said.wholeMatch(of: /what('s| is)? (the )?time( is it)?( now)?/) != nil { return ("clock", [:]) }
        if let m = said.wholeMatch(of: /(set |turn )?(the )?volume (to |at )?(\d+)( percent)?/) { return ("set_volume", ["percent": Double(m.4)!]) }
        if said == "mute" || said == "mute the volume" { return ("set_volume", ["percent": 0.0]) }
        if let m = said.wholeMatch(of: /(pause|play|resume|next|previous|skip)( the| this)?( music| song| track)?/) {
            let verb = ["resume": "play", "skip": "next"][String(m.1)] ?? String(m.1)
            return ("media", ["action": verb])
        }
        if let m = said.wholeMatch(of: /scroll( to)?( the)? (up|down|top|bottom)/) { return ("scroll", ["direction": String(m.3)]) }
        if let m = said.wholeMatch(of: /(press|hit)( the)? (escape|tab|enter|return)( key)?/) { return ("press_key", ["keys": String(m.3)]) }
        if let m = said.wholeMatch(of: /(click|tap|press)( on)?( the)? (.+)/), !words(text).contains(where: ["and", "then", "first", "second", "third", "last", "it", "that", "this", "key"].contains) {
            return ("click", ["name": String(m.4)])
        }
        // "google.com" is a website, not an app.
        if text.contains(/\w\.\w/) { return nil }
        if let m = said.wholeMatch(of: /(open|launch)( up)? ((?!the |my |a )[a-z0-9]+( [a-z0-9]+)?)/), !words(String(m.3)).contains(where: ["and", "then", "file", "folder"].contains) {
            return ("open_app", ["name": String(m.3).capitalized])
        }
        return nil
    }
}
