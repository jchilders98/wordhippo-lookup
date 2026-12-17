import Foundation
import os.log

/// Logs to both the unified log (subsystem com.jeffchilders.wordhippolookup, all values public)
/// and ~/Library/Logs/WordHippoLookup.log, so problems can be diagnosed with plain `tail`.
enum DebugLog {
    private static let logger = Logger(subsystem: "com.jeffchilders.wordhippolookup", category: "app")
    private static let queue = DispatchQueue(label: "wordhippo.debuglog")
    private static let fileURL: URL? = {
        guard let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
        let dir = lib.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("WordHippoLookup.log")
    }()
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func log(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        guard let url = fileURL else { return }
        queue.async {
            let line = formatter.string(from: Date()) + " " + message + "\n"
            guard let data = line.data(using: .utf8) else { return }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(data)
                try? h.close()
            } else {
                try? data.write(to: url)
            }
            // keep the file small
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int, size > 512_000 {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    static var path: String { return fileURL?.path ?? "" }
}
