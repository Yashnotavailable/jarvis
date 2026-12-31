import AppKit
import IOKit.ps

/// Everything Jarvis can do on the Mac.
@MainActor
final class Tools {
    var confirm: (String) async -> Bool = { _ in false }
    var announce: (String) -> Void = { _ in }
    var dryRun = false                     // tests: describe the action instead of doing it

    private let screen = Screen()
    private var timers: [(id: UUID, label: String, end: Date)] = []

    nonisolated private static func tool(_ name: String, _ about: String, _ fields: [String: (String, String)] = [:], optional: Set<String> = []) -> [String: Any] {
        ["name": name, "description": about,
         "inputSchema": ["type": "object",
                         "properties": fields.mapValues { ["type": $0.0, "description": $0.1] },
                         "required": fields.keys.filter { !optional.contains($0) }.sorted()] as [String: Any]]
    }

    nonisolated(unsafe) static let definitions: [[String: Any]] = [
            tool("open_app", "Open or switch to an app.", ["name": ("string", "App name, e.g. Safari")]),
            tool("quit_app", "Quit a running app. The user is asked to confirm.", ["name": ("string", "App name")]),
            tool("open_url", "Open a web page in the browser. For a search, use the site's search URL.", ["url": ("string", "Full http or https address")]),
            tool("set_volume", "Set the speaker volume.", ["percent": ("number", "0 to 100")]),
            tool("media", "Control Spotify or Music playback.", ["action": ("string", "play, pause, next or previous")]),
            tool("system_status", "Battery, volume, disk space, front app and running apps."),
            tool("weather", "Current weather and the next three days for a city.", ["city": ("string", "City name")]),
            tool("set_timer", "Start a timer that is announced aloud when it ends.", ["seconds": ("number", "Length in seconds"), "label": ("string", "What it is for")], optional: ["label"]),
            tool("list_timers", "List running timers and the time left."),
            tool("cancel_timers", "Cancel every running timer."),
            tool("create_reminder", "Add a reminder to the Reminders app.", ["title": ("string", "Reminder text"), "due_in_minutes": ("number", "Minutes from now")], optional: ["due_in_minutes"]),
            tool("create_note", "Save a note in the Notes app.", ["title": ("string", "Title"), "body": ("string", "Text")]),
            tool("find_files", "Find files in the user's home folder by name.", ["name": ("string", "Part of the file name")]),
            tool("open_file", "Open a file or folder found with find_files.", ["path": ("string", "Full path")]),
            tool("list_shortcuts", "List the user's Shortcuts, which can control other apps and smart home devices."),
            tool("run_shortcut", "Run one of the user's Shortcuts. The user is asked to confirm.", ["name": ("string", "Exact name from list_shortcuts")]),
            tool("read_screen", "List the buttons, links, menus and text boxes in the app in front, numbered. Use it before click_number, or when a name isn't found."),
            tool("click", "Click a button, link, menu, tab or text box in the app in front, by its name.", ["name": ("string", "The words on it")]),
            tool("click_number", "Click a control by its number in the latest read_screen or list of matches.", ["number": ("number", "The number")]),
            tool("type_text", "Type into the text box that has the keyboard. Click the box first if needed.", ["text": ("string", "Exactly what to type"), "press_return": ("boolean", "Press Return afterwards, for example to search")], optional: ["press_return"]),
            tool("press_key", "Press a key or shortcut in the app in front, such as return, escape, tab, down, command+t or command+l.", ["keys": ("string", "Joined with +")]),
            tool("scroll", "Scroll the app in front.", ["direction": ("string", "up, down, top or bottom")]),
            tool("sleep_display", "Turn the screen off."),
            tool("remember", "Remember a fact about the user for future conversations, when they ask you to.", ["fact": ("string", "One short sentence")]),
    ]

    func call(_ name: String, _ args: [String: Any]) async -> (text: String, failed: Bool) {
        log("tool: \(name) \(args)")
        do {
            let out = try await run(name, args)
            log("tool result: \(out.prefix(200))")
            return (out, false)
        } catch {
            log("tool failed: \(error.localizedDescription)")
            return (error.localizedDescription, true)
        }
    }

    private func run(_ name: String, _ args: [String: Any]) async throws -> String {
        func text(_ key: String) throws -> String {
            guard let v = (args[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { throw Failure("Missing \(key).") }
            return v
        }
        func number(_ key: String) throws -> Double {
            guard let v = (args[key] as? NSNumber)?.doubleValue ?? Double(args[key] as? String ?? ""), v.isFinite else { throw Failure("Missing \(key).") }
            return v
        }

        switch name {
        case "open_app":
            let app = try text("name")
            guard !app.contains("/") else { throw Failure("Give an app name, not a path.") }
            if dryRun { return "Opened \(app)." }
            try await shell("/usr/bin/open", "-a", app)
            return "Opened \(app)."

        case "quit_app":
            let wanted = try text("name")
            guard let app = NSWorkspace.shared.runningApplications.first(where: {
                $0.activationPolicy == .regular && $0.localizedName?.caseInsensitiveCompare(wanted) == .orderedSame
            }) else { throw Failure("\(wanted) isn't running.") }
            try await approve("Shall I quit \(wanted)?")
            if !dryRun { app.terminate() }
            return "Asked \(wanted) to quit. It may ask about unsaved work."

        case "open_url":
            guard let url = URL(string: try text("url")), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else {
                throw Failure("Only web addresses can be opened.")
            }
            if !dryRun { NSWorkspace.shared.open(url) }
            return "Opened \(url.host!)."

        case "set_volume":
            let level = Int(min(100, max(0, try number("percent"))))
            if !dryRun { try await script("on run argv\nset volume output volume (item 1 of argv as integer)\nset volume output muted false\nend run", "\(level)") }
            return "Volume is \(level) percent."

        case "media":
            let action = try text("action").lowercased()
            let verbs = ["play": "play", "pause": "pause", "next": "next track", "previous": "previous track"]
            guard let verb = verbs[action] else { throw Failure("Unknown action.") }
            let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            let player = running.contains("com.spotify.client") ? "Spotify" : "Music"
            if player == "Music", !running.contains("com.apple.Music"), action != "play" { throw Failure("No music app is running.") }
            if !dryRun { try await script("tell application \"\(player)\" to \(verb)") }
            return "\(player): \(action)."

        case "system_status": return try await status()
        case "weather": return try await weather(text("city"))

        case "set_timer":
            let seconds = try number("seconds")
            guard seconds >= 1, seconds <= 86400 else { throw Failure("Timers run from one second to twenty-four hours.") }
            let label = (try? text("label")) ?? ""
            let id = UUID()
            timers.append((id, label, Date().addingTimeInterval(seconds)))
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                guard let i = self.timers.firstIndex(where: { $0.id == id }) else { return }
                self.timers.remove(at: i)
                if !self.dryRun { NSSound(named: "Glass")?.play() }
                self.announce(label.isEmpty ? "Your timer is done." : "Your timer is done: \(label).")
            }
            return "Timer started. It works while the app stays open."

        case "list_timers":
            if timers.isEmpty { return "No timers." }
            return timers.map { "\($0.label.isEmpty ? "timer" : $0.label): \(Int($0.end.timeIntervalSinceNow)) seconds left" }.joined(separator: "\n")

        case "cancel_timers":
            defer { timers = [] }
            return "Cancelled \(timers.count) timers."

        case "create_reminder":
            let title = try text("title")
            let minutes = (try? number("due_in_minutes")).map { "\(Int($0.rounded()))" } ?? ""
            if !dryRun {
                try await script("""
                on run argv
                set wanted to {name:item 1 of argv}
                if item 2 of argv is not "" then set wanted to wanted & {remind me date:(current date) + (item 2 of argv as integer) * 60}
                tell application "Reminders" to make new reminder with properties wanted
                end run
                """, title, minutes)
            }
            return "Reminder saved."

        case "create_note":
            let title = try text("title"), body = try text("body")
            let html = "<h1>\(escape(title))</h1><p>\(escape(body).replacingOccurrences(of: "\n", with: "<br>"))</p>"
            if !dryRun { try await script("on run argv\ntell application \"Notes\" to make new note with properties {body:item 1 of argv}\nend run", html) }
            return "Note saved."

        case "find_files":
            let found = try await shell("/usr/bin/mdfind", "-onlyin", NSHomeDirectory(), "-name", text("name"))
            let paths = found.split(separator: "\n").filter { !$0.contains("/Library/") && !$0.contains("/node_modules/") }.prefix(10)
            return paths.isEmpty ? "No files found." : paths.joined(separator: "\n")

        case "open_file":
            let url = URL(fileURLWithPath: try text("path")).resolvingSymlinksInPath()
            guard url.path.hasPrefix(NSHomeDirectory() + "/"), FileManager.default.fileExists(atPath: url.path) else {
                throw Failure("That file isn't in the home folder.")
            }
            // Documents open straight away. Anything that could run code is confirmed first.
            let safe: Set<String> = ["pdf", "txt", "md", "rtf", "doc", "docx", "xls", "xlsx", "csv", "ppt", "pptx", "pages", "numbers", "key",
                                     "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "mp3", "m4a", "wav", "aiff", "mp4", "mov", "m4v", "blend"]
            let kind = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let folder = kind?.isDirectory == true && kind?.isPackage != true
            if !folder, !safe.contains(url.pathExtension.lowercased()) { try await approve("Shall I open \(url.lastPathComponent)?") }
            if !dryRun { NSWorkspace.shared.open(url) }
            return "Opened \(url.lastPathComponent)."

        case "list_shortcuts":
            let list = try await shell("/usr/bin/shortcuts", "list")
            return list.isEmpty ? "The user has no Shortcuts." : list

        case "run_shortcut":
            let shortcut = try text("name")
            let list = try await shell("/usr/bin/shortcuts", "list").split(separator: "\n").map(String.init)
            guard list.contains(shortcut) else { throw Failure("There is no Shortcut with that name.") }
            try await approve("Shall I run the shortcut \(shortcut)?")
            if dryRun { return "Done." }
            let out = try await shell("/usr/bin/shortcuts", "run", shortcut)
            return out.isEmpty ? "Done." : out

        case "read_screen":
            try await screen.ready()
            return try await screen.describe()

        case "click", "click_number":
            try await screen.ready()
            let control = name == "click" ? try await screen.named(text("name")) : try screen.numbered(Int(number("number")))
            if Risk.label(control.label) { try await approve("Shall I click \(control.label.prefix(60)) in \(screen.appName)?") }
            if !dryRun { try await screen.click(control) }
            return "Clicked \(control.label.prefix(80))."

        case "type_text":
            let words = try text("text"), enter = (args["press_return"] as? NSNumber)?.boolValue ?? false
            try await screen.ready()
            let focus = try screen.focus()
            if screen.isTerminal { try await approve("Shall I type \(words.prefix(80)) into \(screen.appName)?") }
            else if !focus.editable { throw Failure("No text box is selected. Click one first.") }
            // In a chat or a form, Return sends. In a search box it just searches.
            else if enter || words.contains("\n"), !focus.search { try await approve("Shall I type that in \(screen.appName) and press Return?") }
            if !dryRun {
                try await screen.type(words)
                if enter { try screen.press("return") }
            }
            return "Typed it."

        case "press_key":
            let parts = try text("keys").lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
            let flags: [String: CGEventFlags] = ["command": .maskCommand, "cmd": .maskCommand, "option": .maskAlternate, "alt": .maskAlternate,
                                                 "control": .maskControl, "ctrl": .maskControl, "shift": .maskShift]
            guard let key = parts.last, Keys.codes[key] != nil, parts.dropLast().allSatisfy({ flags[$0] != nil }) else { throw Failure("I don't know that key.") }
            try await screen.ready()
            let focus = try screen.focus()
            if screen.isTerminal || !Risk.isHarmless(parts, inSearchBox: focus.search) {
                try await approve("Shall I press \(parts.joined(separator: " ")) in \(screen.appName)?")
            }
            if !dryRun { try screen.press(key, CGEventFlags(parts.dropLast().compactMap { flags[$0] })) }
            return "Pressed \(parts.joined(separator: " "))."

        case "scroll":
            let direction = try text("direction").lowercased()
            try await screen.ready()
            if !dryRun { try screen.scroll(direction) }
            return "Scrolled \(direction)."

        case "sleep_display":
            if !dryRun { try await shell("/usr/bin/pmset", "displaysleepnow") }
            return "Screen off."

        case "remember":
            let fact = try text("fact").replacingOccurrences(of: "\n", with: " ")
            if !dryRun {
                let old = (try? String(contentsOf: Config.memoryFile, encoding: .utf8)) ?? ""
                try (old + "- \(fact)\n").write(to: Config.memoryFile, atomically: true, encoding: .utf8)
            }
            return "Remembered."

        default: throw Failure("There is no tool called \(name).")
        }
    }

    private func approve(_ question: String) async throws {
        guard await confirm(question) else { throw Failure("The user did not confirm, so nothing was done.") }
    }

    private func status() async throws -> String {
        var lines: [String] = []
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  let level = d[kIOPSCurrentCapacityKey] as? Int else { continue }
            lines.append("Battery: \(level)%, \(d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue ? "plugged in" : "on battery")")
        }
        lines.append("Volume: \(try await script("output volume of (get volume settings)"))%")
        let disk = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = disk?.volumeAvailableCapacityForImportantUsage { lines.append("Free disk space: \(free / 1_000_000_000) GB") }
        lines.append("Front app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")")
        lines.append("Running: " + NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName).joined(separator: ", "))
        return lines.joined(separator: "\n")
    }

    private func weather(_ city: String) async throws -> String {
        func get(_ base: String, _ query: [String: String]) async throws -> [String: Any] {
            var parts = URLComponents(string: base)!
            parts.queryItems = query.map { URLQueryItem(name: $0, value: $1) }
            let (data, _) = try await URLSession.shared.data(for: URLRequest(url: parts.url!, timeoutInterval: 8))
            return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        }
        let search = try await get("https://geocoding-api.open-meteo.com/v1/search", ["name": city, "count": "1"])
        guard let place = (search["results"] as? [[String: Any]])?.first, let lat = place["latitude"], let lon = place["longitude"] else {
            throw Failure("I couldn't find a place called \(city).")
        }
        let forecast = try await get("https://api.open-meteo.com/v1/forecast", [
            "latitude": "\(lat)", "longitude": "\(lon)", "timezone": "auto", "forecast_days": "3",
            "current": "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m",
            "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"])
        let useful: [String: Any] = ["place": "\(place["name"] ?? city), \(place["country"] ?? "")", "codes": "WMO weather codes, Celsius, km/h",
                                     "current": forecast["current"] ?? "", "daily": forecast["daily"] ?? ""]
        return String(decoding: try JSONSerialization.data(withJSONObject: useful), as: UTF8.self)
    }

    private func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Values are passed as arguments, never pasted into the script.
    @discardableResult private func script(_ source: String, _ args: String...) async throws -> String {
        try await shell("/usr/bin/osascript", ["-e", source, "--"] + args)
    }
    @discardableResult private func shell(_ path: String, _ args: String...) async throws -> String { try await shell(path, args) }

    private func shell(_ path: String, _ args: [String]) async throws -> String {
        try await Task.detached {
            let p = Process(), out = Pipe(), err = Pipe()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
            try p.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { if p.isRunning { p.terminate() } }
            let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let problem = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                if problem.contains("-1743") { throw Failure("macOS hasn't allowed me to control that app. It can be allowed in System Settings, Privacy and Security, Automation.") }
                throw Failure(problem.isEmpty ? "That didn't work." : String(problem.prefix(300)))
            }
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }
}

/// Decides which on-screen actions need a spoken yes. Claude has no say in this.
enum Risk {
    private static let words: Set<String> = [
        "send", "reply", "post", "publish", "share", "tweet", "submit", "delete", "remove", "erase", "discard", "trash", "empty", "reset", "format",
        "buy", "pay", "purchase", "order", "checkout", "donate", "transfer", "subscribe", "bid", "trade", "sell", "withdraw", "deposit",
        "install", "uninstall", "update", "allow", "authorize", "authorise", "approve", "accept", "agree", "grant", "confirm", "enable", "disable",
        "quit", "restart", "shutdown", "shut", "logout", "unsubscribe", "unfollow", "block", "leave", "deactivate", "revoke", "call",
        "book", "reserve", "merge", "deploy", "overwrite", "replace", "ok", "yes", "continue", "proceed", "don't", "run", "apply"]

    static func label(_ label: String) -> Bool {
        let said = Phrase.words(label)
        if said.contains(where: words.contains) { return true }
        let joined = said.joined(separator: " ")
        return ["log out", "sign out", "sign up", "check out", "place order", "turn off", "turn on", "close account"].contains(where: joined.contains)
    }

    static func isHarmless(_ keys: [String], inSearchBox: Bool) -> Bool {
        guard let key = keys.last else { return false }
        let held = Set(keys.dropLast().map { ["cmd": "command", "ctrl": "control", "alt": "option"][$0] ?? $0 })
        if ["return", "enter"].contains(key) { return held.isEmpty && inSearchBox }
        if held.isEmpty || held == ["shift"] {
            return ["escape", "tab", "left", "right", "up", "down", "home", "end", "pageup", "pagedown"].contains(key)
        }
        // New tab or window, address bar, find, reload, copy, select all, undo, zoom-free basics.
        return held == ["command"] && ["t", "n", "l", "f", "r", "c", "a", "z", "up", "down", "left", "right"].contains(key)
    }
}
