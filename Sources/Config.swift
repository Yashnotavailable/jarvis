import Foundation

/// Settings live in ~/Library/Application Support/Jarvis/config.json
struct Config: Codable {
    var model = "claude-haiku-5-5"   // quickest replies; try claude-sonnet-5-6 or claude-opus-5-6 for harder questions
    var address = "boss"             // what Jarvis calls you
    var voice = ""                   // a macOS voice name; empty picks the best British voice installed
    var locale = ""                  // e.g. "en_IN"; empty follows this Mac's region

    var hotkey = "option+j"          // turns listening on and off from any app

    init() {}
    init(from decoder: Decoder) throws {   // a setting left out of the file keeps its default
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? model
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? address
        voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? voice
        locale = try c.decodeIfPresent(String.self, forKey: .locale) ?? locale
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey) ?? hotkey
    }

    static let folder: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jarvis")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return url
    }()
    static let memoryFile = folder.appendingPathComponent("memory.txt")

    static func load() -> Config {
        let file = folder.appendingPathComponent("config.json")
        if let data = try? Data(contentsOf: file) {
            if let config = try? JSONDecoder().decode(Config.self, from: data) { return config }
            log("config.json is not valid, using defaults")
            return Config()
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(Config()).write(to: file)
        return Config()
    }
}

let startTime = Date()
func log(_ message: String) {
    FileHandle.standardError.write(Data(String(format: "[%6.2f] %@\n", Date().timeIntervalSince(startTime), message).utf8))
}
