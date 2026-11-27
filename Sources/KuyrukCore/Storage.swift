import Foundation
import Darwin

public final class QueueFile {
    public let url: URL
    private let lockFile: Int32
    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        url = directory.appendingPathComponent("queue.json")
        let fd = Darwin.open(directory.appendingPathComponent("queue.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw QueueError("Görev deposu açılamadı.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw QueueError("Bu kuyruk başka bir Kuyruk penceresinde açık.")
        }
        lockFile = fd
    }
    deinit { close(lockFile) }
    public func load() throws -> QueueData {
        let bytes: Data
        do { bytes = try Data(contentsOf: url) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return QueueData() }
        let result = try JSONDecoder().decode(QueueData.self, from: bytes)
        guard (1...QueueData.currentVersion).contains(result.version) else { throw QueueError("Görev deposu bu sürümle okunamıyor.") }
        return result
    }
    public func write(_ data: QueueData) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(data).write(to: url, options: .atomic)
    }
}
