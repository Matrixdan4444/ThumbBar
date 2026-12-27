import Foundation
import os

/// Потокобезопасный файловый логгер ThumbBar.
/// Пишет в стандартную папку macOS: ~/Library/Logs/ThumbBar/thumbbar.log.
/// По умолчанию (тихий режим) сохраняет только ключевые события жизненного цикла и ошибки;
/// подробная запись жестов включается флагом verboseLogging в Pro → Отладка.
final class ThumbBarLog {
    static let shared = ThumbBarLog()

    /// Теги, которые записываются всегда (даже при выключенном подробном логировании).
    private static let alwaysLoggedTags: Set<String> = ["APP", "HUD", "HAPTIC", "MARK", "LOG"]
    private static let maxLogBytes: UInt64 = 5_000_000

    let fileURL: URL
    private let backupURL: URL
    private let queue = DispatchQueue(label: "com.daniil.thumbbar.log")
    private let verboseLock = OSAllocatedUnfairLock(initialState: false)
    private var handle: FileHandle?
    private let formatter: ISO8601DateFormatter

    var isVerbose: Bool {
        verboseLock.withLock { $0 }
    }

    var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if fileURL.path.hasPrefix(home) {
            return "~" + fileURL.path.dropFirst(home.count)
        }
        return fileURL.path
    }

    private init() {
        let fm = FileManager.default
        let logsDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ThumbBar", isDirectory: true)
        if (try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: logsDir.path) {
            fileURL = logsDir.appendingPathComponent("thumbbar.log")
            backupURL = logsDir.appendingPathComponent("thumbbar.log.1")
        } else {
            fileURL = fm.temporaryDirectory.appendingPathComponent("thumbbar.log")
            backupURL = fm.temporaryDirectory.appendingPathComponent("thumbbar.log.1")
        }

        formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withTime, .withFractionalSeconds]

        openFile()
    }

    func setVerbose(_ enabled: Bool) {
        let changed = verboseLock.withLock { state -> Bool in
            guard state != enabled else { return false }
            state = enabled
            return true
        }
        if changed {
            log("LOG", "verbose=\(enabled)")
        }
    }

    func log(_ tag: String, _ message: String) {
        guard Self.alwaysLoggedTags.contains(tag) || isVerbose else { return }
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] [\(tag)] \(message)\n"
        queue.async { [weak self] in
            guard let self else { return }
            if let data = line.data(using: .utf8) {
                self.handle?.write(data)
            }
        }
    }

    func mark(_ label: String) {
        log("MARK", "===== \(label) =====")
    }

    func clear() {
        queue.async { [weak self] in
            guard let self else { return }
            try? self.handle?.close()
            try? Data().write(to: self.fileURL)
            self.openFile()
            let ts = self.formatter.string(from: Date())
            if let data = "[\(ts)] [LOG] cleared\n".data(using: .utf8) {
                self.handle?.write(data)
            }
        }
    }

    private func openFile() {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil)
        } else if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
                  let size = attrs[.size] as? UInt64, size > Self.maxLogBytes {
            try? fm.removeItem(at: backupURL)
            try? fm.moveItem(at: fileURL, to: backupURL)
            fm.createFile(atPath: fileURL.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: fileURL)
        _ = try? handle?.seekToEnd()
    }
}
