import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Reads and operates the controls of the app in front, through macOS Accessibility.
@MainActor
final class Screen {
    struct Control: @unchecked Sendable {
        let element: AXUIElement
        let role: String
        let label: String
        let frame: CGRect
        let visible: Bool
        var isField: Bool { ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) }
        var kind: String { role.replacingOccurrences(of: "AX", with: "").lowercased() }
    }

    private(set) var target: NSRunningApplication?
    private var listed: [Control] = []
    private var observer: NSObjectProtocol?

    init() {
        let me = getpid()
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != me { target = front }
        // "Click Save" means the app the user was in, even when Jarvis's own window is in front.
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != me else { return }
            MainActor.assumeIsolated { self?.target = app }
        }
    }

    var appName: String { target?.localizedName ?? "the app" }

    /// Text typed here runs as commands.
    var isTerminal: Bool {
        let id = target?.bundleIdentifier?.lowercased() ?? ""
        return ["terminal", "iterm", "warp", "ghostty", "kitty", "alacritty", "vscode", "cursor", "xcode", "jetbrains", "scripteditor"].contains(where: id.contains)
    }

    func ready() async throws {
        let ask = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(ask) else {
            throw Failure("I need permission to control the screen. Turn on Jarvis in System Settings, Privacy and Security, Accessibility, then ask me again.")
        }
        guard let target, !target.isTerminated else { throw Failure("I can't tell which app you mean. Click on it once, then ask me again.") }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier {
            target.activate()
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    /// Numbered controls, for Claude to choose from.
    func describe() async throws -> String {
        listed = Array(await controls().filter(\.visible).prefix(150))
        guard !listed.isEmpty else { throw Failure("\(appName) doesn't show any controls I can use.") }
        return "App: \(appName)\n" + listed.enumerated().map { "\($0 + 1). \($1.kind): \($1.label.prefix(80))" }.joined(separator: "\n")
    }

    func numbered(_ n: Int) throws -> Control {
        guard listed.indices.contains(n - 1) else { throw Failure("There is no control \(n). Read the screen again.") }
        let c = listed[n - 1]
        // The page may have changed since it was read.
        guard Self.label(c.element, role: c.role) == c.label else { throw Failure("The screen has changed. Read it again.") }
        return c
    }

    /// Finds the one control that matches what the user called it.
    func named(_ name: String) async throws -> Control {
        let all = await controls()
        let best = Self.matches(name, in: all)
        guard let first = best.first else { throw Failure("I can't see \"\(name)\" in \(appName).") }
        // The same link is often present twice (picture and text); that isn't a real choice.
        if Set(best.map { $0.label.lowercased() + $0.role }).count > 1 {
            listed = Array(best.prefix(12))
            throw Failure("Several controls match:\n" + listed.enumerated().map { "\($0 + 1). \($1.kind): \($1.label.prefix(80))" }.joined(separator: "\n"))
        }
        return first
    }

    nonisolated static func matches(_ name: String, in all: [Control]) -> [Control] {
        let kinds: Set = ["button", "link", "tab", "menu", "field", "box", "checkbox", "icon", "the", "on"]
        let said = Phrase.words(name)
        let trimmed = said.filter { !kinds.contains($0) }
        let wanted = (trimmed.isEmpty ? said : trimmed).joined(separator: " ")
        guard !wanted.isEmpty else { return [] }
        func score(_ c: Control) -> Int {
            let words = Phrase.words(c.label).joined(separator: " ")
            let base = words == wanted || words == said.joined(separator: " ") ? 6
                : (" " + words).hasPrefix(" " + wanted + " ") ? 4
                : (" " + words + " ").contains(" " + wanted + " ") ? 2 : 0
            return base == 0 ? 0 : base + (c.visible ? 1 : 0)
        }
        let scored = all.map { ($0, score($0)) }
        let top = scored.map(\.1).max() ?? 0
        return top == 0 ? [] : scored.filter { $0.1 == top }.map(\.0)
    }

    func click(_ c: Control) async throws {
        if !c.visible { AXUIElementPerformAction(c.element, "AXScrollToVisible" as CFString) }
        if c.isField {
            guard AXUIElementSetAttributeValue(c.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) != .success else { return }
        } else if AXUIElementPerformAction(c.element, kAXPressAction as CFString) == .success { return }
        // Some controls only answer to a real mouse click.
        try await Task.sleep(for: .milliseconds(150))
        let frame = Self.frame(c.element) ?? c.frame
        let point = CGPoint(x: frame.midX, y: frame.midY)
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        var pid: pid_t = 0
        if let hit { AXUIElementGetPid(hit, &pid) }
        guard frame.width > 1, pid == target?.processIdentifier else { throw Failure("\"\(c.label)\" is covered or off screen.") }
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    // MARK: Keyboard and scrolling

    /// What has the keyboard: whether anything can be typed there, and whether it is a search or address box.
    func focus() throws -> (editable: Bool, search: Bool) {
        var value: CFTypeRef?
        let app = AXUIElementCreateApplication(target?.processIdentifier ?? 0)
        AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value)
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return (false, false) }
        let element = value as! AXUIElement
        let role = Self.string(element, kAXRoleAttribute), subrole = Self.string(element, kAXSubroleAttribute)
        if subrole == "AXSecureTextField" || IsSecureEventInputEnabled() { throw Failure("That's a password box. Please type that one yourself.") }
        let field = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
        let about = Phrase.words(Self.label(element, role: role) + " " + Self.string(element, "AXPlaceholderValue"))
        let search = field && (subrole == "AXSearchField" || role == "AXSearchField" || about.contains { ["search", "find", "address", "url"].contains($0) })
        return (field, search)
    }

    func type(_ text: String) async throws {
        for character in text {
            var units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                event?.post(tap: .cghidEventTap)
            }
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    func press(_ key: String, _ flags: CGEventFlags = []) throws {
        guard let code = Keys.codes[key] else { throw Failure("I don't know the key \(key).") }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    func scroll(_ direction: String) throws {
        switch direction {
        case "top": try press("up", .maskCommand)
        case "bottom": try press("down", .maskCommand)
        case "up", "down":
            guard let window = Self.window(of: target?.processIdentifier ?? 0), let frame = Self.frame(window) else { throw Failure("There's no window to scroll.") }
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: Int32(frame.height * 0.7) * (direction == "up" ? 1 : -1), wheel2: 0, wheel3: 0)
            event?.location = CGPoint(x: frame.midX, y: frame.midY)
            event?.post(tap: .cghidEventTap)
        default: throw Failure("I can scroll up, down, to the top or to the bottom.")
        }
    }

    // MARK: Reading the control tree

    private func controls() async -> [Control] {
        guard let pid = target?.processIdentifier else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        // Chrome and Electron apps only describe their pages once asked.
        let first = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
        let second = Self.string(app, "AXEnhancedUserInterface") != "1"
            && AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success
        if (first || second), !woken.contains(pid) {
            woken.insert(pid)
            try? await Task.sleep(for: .milliseconds(600))
        }
        return await Task.detached { Self.collect(pid) }.value
    }
    private var woken: Set<pid_t> = []

    nonisolated static func window(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        for key in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, key as CFString, &value) == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                return (value as! AXUIElement)
            }
        }
        return children(app).first { string($0, kAXRoleAttribute) == "AXWindow" }
    }

    nonisolated static func collect(_ pid: pid_t) -> [Control] {
        let useful: Set = ["AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
                           "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXTab", "AXDisclosureTriangle", "AXSwitch", "AXCell", "AXRow", "AXImage", "AXSlider"]
        let app = AXUIElementCreateApplication(pid)
        let deadline = Date().addingTimeInterval(3)
        var found: [Control] = [], seen = 0

        func walk(_ element: AXUIElement, _ area: CGRect?, _ depth: Int) {
            seen += 1
            guard seen < 6000, depth < 60, Date() < deadline else { return }
            let role = string(element, kAXRoleAttribute)
            if useful.contains(role), string(element, kAXEnabledAttribute) != "0" {
                let box = frame(element) ?? .zero
                let name = label(element, role: role)
                let clickable = role != "AXImage" && role != "AXCell" && role != "AXRow" || !name.isEmpty
                if !name.isEmpty, clickable {
                    found.append(Control(element: element, role: role, label: name, frame: box,
                                         visible: box.width > 1 && box.height > 1 && (area?.intersects(box) ?? true)))
                }
            }
            if role == "AXMenuBarItem", string(element, kAXSelectedAttribute) != "1" { return }     // closed menu
            for child in children(element) { walk(child, area, depth + 1) }
        }
        if let window = window(of: pid) { walk(window, frame(window), 0) }
        var bar: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success, let bar { walk(bar as! AXUIElement, nil, 0) }
        return found
    }

    nonisolated static func label(_ element: AXUIElement, role: String) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute] {
            let text = string(element, key)
            if !text.isEmpty { return clean(text) }
        }
        // What's typed in a field is private and isn't its name.
        if ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role) {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXTitleUIElementAttribute as CFString, &value) == .success, let value {
                let text = string(value as! AXUIElement, kAXValueAttribute)
                if !text.isEmpty { return clean(text) }
            }
            return string(element, kAXSubroleAttribute) == "AXSecureTextField" ? "password" : string(element, kAXSubroleAttribute) == "AXSearchField" ? "search" : "text box"
        }
        // Links and rows usually carry their name in the text inside them.
        func inner(_ e: AXUIElement, _ depth: Int) -> [String] {
            if depth > 4 { return [] }
            return children(e).prefix(8).flatMap { child -> [String] in
                let role = string(child, kAXRoleAttribute)
                if role == "AXStaticText" { return [string(child, kAXValueAttribute)] }
                if role == "AXTextField" { return [] }
                return inner(child, depth + 1)
            }
        }
        return clean(inner(element, 0).joined(separator: " "))
    }

    nonisolated private static func clean(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    nonisolated static func string(_ element: AXUIElement, _ key: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return "" }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }
    nonisolated private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }
    nonisolated static func frame(_ element: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &s) == .success, let p, let s else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &origin)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }
}
