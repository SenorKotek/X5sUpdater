import Foundation
final class LogStore {
    private(set) var text = ""
    private var handle: FileHandle?
    private(set) var url: URL?
    func append(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        text += line
        if text.count > 200_000 { text = String(text.suffix(180_000)) }
        if handle == nil {
            let base: URL
            if CommandLine.arguments.contains("--preview") { base = URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("X5sUpdater-preview") }
            else { base = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("X5sUpdater/Logs") }
            do {
                try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
                let target = base.appendingPathComponent("session-\(UUID().uuidString).log")
                guard FileManager.default.createFile(atPath:target.path,contents:nil) else { return }
                handle = try FileHandle(forWritingTo:target); url = target
            } catch { text += "Could not save the log. \(error.localizedDescription)\n" }
        }
        try? handle?.write(contentsOf: Data(line.utf8))
        try? handle?.synchronize()
    }
    deinit { try? handle?.close() }
}
