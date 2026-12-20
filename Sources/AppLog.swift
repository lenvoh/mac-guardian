import Foundation

enum AppPaths {
    static let supportDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MacGuardian", isDirectory: true)
    static let logDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/MacGuardian", isDirectory: true)

    static let wallpaperLog = logDir.appendingPathComponent("wallpaper.log")
    static let soundBridgeLog = logDir.appendingPathComponent("soundbridge.log")
    static let soundBridgeState = supportDir.appendingPathComponent("soundbridge-state.json")
    static let soundBridgeLock = supportDir.appendingPathComponent("soundbridge.lock")
}

/// Small rotating file logger. One instance per log file; all appends are serialized.
final class FileLogger {
    let url: URL
    private let queue = DispatchQueue(label: "local.mac-guardian.logger")
    private let maxBytes: UInt64 = 512 * 1024
    private let formatter: DateFormatter

    init(url: URL) {
        self.url = url
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        self.formatter = f
    }

    func timestamp(_ date: Date = Date()) -> String {
        formatter.string(from: date)
    }

    func log(_ message: String) {
        let line = "[\(timestamp())] \(message)\n"
        queue.async {
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: self.url.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                if let attrs = try? fm.attributesOfItem(atPath: self.url.path),
                   let size = attrs[.size] as? NSNumber,
                   size.uint64Value > self.maxBytes {
                    let old = URL(fileURLWithPath: self.url.path + ".1")
                    try? fm.removeItem(at: old)
                    try? fm.moveItem(at: self.url, to: old)
                }
                let text = line
                if let handle = try? FileHandle(forWritingTo: self.url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    if let data = text.data(using: .utf8) { try? handle.write(contentsOf: data) }
                } else {
                    try text.write(to: self.url, atomically: true, encoding: .utf8)
                }
            } catch {
                // Logging must never crash the app.
            }
        }
    }
}
