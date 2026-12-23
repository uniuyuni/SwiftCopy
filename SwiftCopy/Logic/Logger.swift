import Foundation

nonisolated final class Logger: @unchecked Sendable {
    static let shared = Logger()
    private let logFileURL: URL?
    // Serial queue: log() is called from the background copy thread.
    private let queue = DispatchQueue(label: "SwiftCopy.Logger")
    private let formatter = ISO8601DateFormatter()

    private init() {
        let fileManager = FileManager.default
        let logsDir = fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs")
            .appendingPathComponent("SwiftCopy")
        if let logsDir {
            do {
                try fileManager.createDirectory(at: logsDir, withIntermediateDirectories: true, attributes: nil)
            } catch {
                NSLog("SwiftCopy: cannot create log folder: %@", error.localizedDescription)
            }
        }
        logFileURL = logsDir?.appendingPathComponent("application.log")
    }

    func log(_ message: String, level: String = "INFO") {
        queue.async {
            guard let url = self.logFileURL else { return }
            let line = "[\(self.formatter.string(from: Date()))] [\(level)] \(message)\n"
            do {
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data(line.utf8))
                } else {
                    try Data(line.utf8).write(to: url)
                }
            } catch {
                NSLog("SwiftCopy: cannot write log: %@", error.localizedDescription)
            }
        }
    }

    func info(_ message: String) {
        log(message, level: "INFO")
    }

    func error(_ message: String) {
        log(message, level: "ERROR")
    }
}
