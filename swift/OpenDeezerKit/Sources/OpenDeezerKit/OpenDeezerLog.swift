import Foundation

/// Appends diagnostic events to `Documents/OpenDeezer.log`.
/// Messages must not include credentials, cookies, request bodies, or URL query items.
public enum OpenDeezerLog {
    public static var fileURL: URL { Logger.shared.fileURL }
    public static func write(_ message: String) { Logger.shared.write(message) }
}

private final class Logger: @unchecked Sendable {
    static let shared = Logger()
    private let lock = NSLock()
    let fileURL: URL

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        fileURL = documents.appendingPathComponent("OpenDeezer.log", isDirectory: false)
    }

    func write(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        guard let data = "[\(timestamp)] \(message.replacingOccurrences(of: "\n", with: " "))\n".data(using: .utf8) else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            NSLog("OpenDeezer file logging failed: %@", error.localizedDescription)
        }
    }
}
