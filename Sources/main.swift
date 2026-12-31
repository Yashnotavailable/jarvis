import AppKit
import SwiftUI

signal(SIGPIPE, SIG_IGN)
let args = CommandLine.arguments

if let i = args.firstIndex(of: "--mcp"), i + 1 < args.count {
    relay(args[i + 1])
} else if let i = args.firstIndex(of: "--simulate"), i + 2 < args.count {
    // --simulate audio.aiff seconds: hears the file instead of the microphone, speaks silently,
    // and only describes its actions.
    MainActor.assumeIsolated {
        let assistant = Assistant(silent: true)
        assistant.tools.dryRun = true
        Task { await assistant.start(file: URL(fileURLWithPath: args[i + 1])) }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(args[i + 2]) ?? 30)) { MainActor.assumeIsolated { assistant.shutdown() }; exit(0) }
    }
    RunLoop.main.run()
} else if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    MainActor.assumeIsolated {
        let assistant = Assistant(silent: true)
        assistant.pose()
        let renderer = ImageRenderer(content: OrbView(assistant: assistant))
        renderer.scale = 2
        let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
        try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[i + 1]))
    }
} else if let i = args.firstIndex(of: "--icon"), i + 1 < args.count {
    MainActor.assumeIsolated {
        let renderer = ImageRenderer(content: Orb(state: .standby, tint: .cyan).frame(width: 260, height: 260).padding(20)
            .background(Color(red: 0.02, green: 0.04, blue: 0.08), in: RoundedRectangle(cornerRadius: 66))
            .padding(32).frame(width: 364, height: 364))
        renderer.scale = 1024.0 / 364
        let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
        try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[i + 1]))
    }
} else {
    JarvisApp.main()
}
