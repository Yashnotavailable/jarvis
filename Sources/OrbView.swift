import SwiftUI

struct OrbView: View {
    let assistant: Assistant

    private var tint: Color {
        switch assistant.state {
        case .muted: .gray
        case .problem: .red
        case .confirming: .orange
        case .listening: .mint
        default: .cyan
        }
    }
    private var label: String {
        switch assistant.state {
        case .starting: "Starting…"
        case .standby: "Say “Jarvis”"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .confirming: "Say yes or no"
        case .muted: "Microphone ignored"
        case .problem: "Needs attention"
        }
    }

    var body: some View {
        VStack(spacing: 18) {
            Orb(state: assistant.state, tint: tint)
                .frame(width: 260, height: 260)
                .accessibilityHidden(true)

            Text(label).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(tint)

            VStack(spacing: 10) {
                Text(assistant.heard).foregroundStyle(.white.opacity(0.65))
                Text(assistant.reply.trimmingCharacters(in: .whitespacesAndNewlines)).foregroundStyle(.white)
            }
            .font(.system(size: 15))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .top)

            Button(assistant.state == .muted ? "Resume listening" : "Mute", systemImage: assistant.state == .muted ? "mic" : "mic.slash") {
                assistant.toggleMute()
            }
            .keyboardShortcut("m", modifiers: .command)
            .help(assistant.hotkeyWorks ? "\(assistant.hotkeyName) works from any app" : "")
            .disabled(assistant.state == .starting || assistant.state == .problem)
        }
        .padding(28)
        .frame(width: 400, height: 540)
        .background(Color(red: 0.02, green: 0.04, blue: 0.08))
        .environment(\.colorScheme, .dark)
    }
}

struct Orb: View {
    let state: Assistant.State
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            Canvas { canvas, size in draw(canvas, size, context.date.timeIntervalSinceReferenceDate) }
        }
    }

    private func draw(_ canvas: GraphicsContext, _ size: CGSize, _ t: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let speed: Double = [.thinking: 3.0, .speaking: 1.4, .listening: 0.9, .muted: 0][state] ?? 0.4
        let beat: Double = switch state {
        case .speaking: 0.5 + 0.3 * sin(t * 11) + 0.2 * sin(t * 17.3)
        case .listening, .confirming: 0.5 + 0.5 * sin(t * 4)
        case .muted: 0
        default: 0.3 + 0.2 * sin(t * 1.6)
        }
        func ring(_ radius: Double, _ width: Double, segments: Int, fill: Double, spin: Double, opacity: Double) {
            for i in 0..<segments {
                let step = 360 / Double(segments), start = Double(i) * step + t * spin * speed
                var path = Path()
                path.addArc(center: center, radius: radius, startAngle: .degrees(start), endAngle: .degrees(start + step * fill), clockwise: false)
                canvas.stroke(path, with: .color(tint.opacity(opacity)), style: StrokeStyle(lineWidth: width, lineCap: .butt))
            }
        }
        let glow = 62 + 14 * beat
        canvas.fill(Path(ellipseIn: CGRect(x: center.x - glow, y: center.y - glow, width: glow * 2, height: glow * 2)),
                    with: .radialGradient(Gradient(colors: [.white.opacity(0.9), tint.opacity(0.7), tint.opacity(0)]), center: center, startRadius: 0, endRadius: glow))
        ring(76, 3, segments: 1, fill: 1, spin: 0, opacity: 0.5)
        ring(88, 9, segments: 10, fill: 0.72, spin: 18, opacity: 0.75)
        ring(103, 1.5, segments: 3, fill: 0.8, spin: -30, opacity: 0.6)
        ring(116, 5, segments: 48, fill: 0.35, spin: 8, opacity: 0.35 + 0.35 * beat)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let assistant = Assistant()
    func applicationDidFinishLaunching(_ n: Notification) {
        guard !CommandLine.arguments.contains("--no-mic") else { return }
        Task { await assistant.start() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) { assistant.shutdown() }
}

struct JarvisApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    var body: some Scene {
        Window("Jarvis", id: "main") { OrbView(assistant: delegate.assistant) }
            .windowResizability(.contentSize)
            .windowStyle(.hiddenTitleBar)
    }
}
