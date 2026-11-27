import AppKit
import Observation
import KuyrukCore

struct LabSettings: Codable, Equatable, Sendable {
    var host: String
    var mount = ""
    var python = "python3"
    var llamaServer = ""
    var ollamaPort = 11434
    var ports = [8000, 8080, 1234]
    init(_ site: LabSite) { host = site.rawValue }
    func validated() throws -> Self {
        guard host.range(of: #"^(?:[A-Za-z0-9_][A-Za-z0-9_.-]*@)?[A-Za-z0-9][A-Za-z0-9_.-]{0,252}$"#, options: .regularExpression) != nil else {
            throw QueueError("Geçerli bir SSH adı veya kullanıcı@cihaz gir.")
        }
        let paths = [mount, llamaServer] + (python == "python3" ? [] : [python])
        guard !python.isEmpty, paths.allSatisfy({ ($0.isEmpty || $0.hasPrefix("/")) && !$0.contains("\n") && !$0.contains("\0") }) else {
            throw QueueError("Uzak dosya yollarını / ile başlayan tam yol olarak gir.")
        }
        guard ports.count <= 10, ([ollamaPort] + ports).allSatisfy({ (1...65535).contains($0) }) else {
            throw QueueError("Model hizmeti portlarını 1–65535 arasında gir.")
        }
        return self
    }
}

struct DiskModel: Codable, Equatable, Identifiable, Sendable {
    let id, name, format, path: String
    let bytes: Int64
    let engine, reason: String?
}
struct LabSnapshot: Codable, Equatable, Sendable {
    let mount: String
    let when: Double
    let models: [DiskModel]
    let partial: Bool
}
private struct LabCache: Codable { let settings: LabSettings; let snapshot: LabSnapshot }
struct LabFailure: LocalizedError {
    let message: String
    let transient: Bool
    var errorDescription: String? { message }
}
private struct WireFailure: Decodable { let error: String; let transient: Bool }

enum LabProcess {
    static var resources: URL {
        let path = "KuyrukPlugins/plugins/kuyruk-yerel"
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent(path),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent("bridge.py").path) { return bundled }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources").appendingPathComponent(path)
    }

    static func run(_ executable: URL, _ args: [String], input: Data? = nil, mergeErrors: Bool = false, timeoutSeconds: Int? = nil) throws -> (Int32, Data) {
        let process = Process(), output = Pipe(), writer = Pipe()
        process.executableURL = executable
        process.arguments = args
        process.standardInput = input != nil ? writer as Any : FileHandle.nullDevice as Any
        process.standardOutput = output
        process.standardError = mergeErrors ? output as Any : FileHandle.nullDevice as Any
        try process.run()
        let timeout = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timeout.schedule(deadline: .now() + .seconds(timeoutSeconds ?? (input == nil ? 90 : 925)))
        timeout.setEventHandler { if process.isRunning { process.terminate() } }
        timeout.resume()
        defer { timeout.cancel() }
        if let input {
            do { try writer.fileHandleForWriting.write(contentsOf: input); try writer.fileHandleForWriting.close() }
            catch { try? writer.fileHandleForWriting.close(); if process.isRunning { process.terminate() }; throw error }
        }
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }

    static func request<T: Decodable & Sendable>(_ type: T.Type, site: LabSite, task: LocalTask? = nil, prompt: String = "", settings: URL) async throws -> T {
        let script = resources.appendingPathComponent("bridge.py")
        return try await Task.detached(priority: .utility) {
            var payload = ["op": task == nil ? "list" : "run", "site": site.rawValue]
            if let task { payload["model"] = task.model; payload["prompt"] = prompt }
            let (status, bytes) = try run(URL(fileURLWithPath: "/usr/bin/python3"), [script.path, "--request", settings.path],
                                          input: JSONEncoder().encode(payload))
            guard status == 0 else { throw QueueError("Yerel model bağlantısı başlatılamadı. Mac’te Python 3 kurulumunu kontrol et.") }
            if let error = try? JSONDecoder().decode(WireFailure.self, from: bytes) {
                throw LabFailure(message: error.error, transient: error.transient)
            }
            return try JSONDecoder().decode(type, from: bytes)
        }.value
    }
}

@Observable @MainActor
final class LocalModelLab {
    private(set) var settings: [String: LabSettings] = [:]
    private(set) var snapshots: [LabSite: LabSnapshot] = [:]
    private(set) var loading = Set<LabSite>()
    private(set) var messages: [LabSite: String] = [:]
    private(set) var installing = false
    private(set) var installationMessage = ""
    let directory: URL
    var settingsURL: URL { directory.appendingPathComponent("lab-settings.json") }
    var mcpCommand: URL { LabProcess.resources.appendingPathComponent("kuyruk-mcp") }
    @ObservationIgnored private let generateOverride: ((LocalTask, String) async throws -> LocalReply)?

    init(directory: URL, generate: ((LocalTask, String) async throws -> LocalReply)? = nil) {
        self.directory = directory
        self.generateOverride = generate
        do {
            if FileManager.default.fileExists(atPath: settingsURL.path) {
                settings = try JSONDecoder().decode([String: LabSettings].self, from: Data(contentsOf: settingsURL))
            }
        } catch { for site in LabSite.allCases { messages[site] = "Bağlantı ayarları okunamadı. Cihaz ayarlarını kontrol et." } }
        for site in LabSite.allCases {
            if let bytes = try? Data(contentsOf: cacheURL(site)), let cached = try? JSONDecoder().decode(LabCache.self, from: bytes),
               cached.settings == connection(site) { snapshots[site] = cached.snapshot }
        }
    }
    func connection(_ site: LabSite) -> LabSettings { settings[site.rawValue] ?? LabSettings(site) }
    private func cacheURL(_ site: LabSite) -> URL { directory.appendingPathComponent("models-\(site.rawValue).json") }
    func save(_ value: LabSettings, site: LabSite) throws {
        var next = settings
        next[site.rawValue] = try value.validated()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(next).write(to: settingsURL, options: .atomic)
        if value != connection(site) { snapshots[site] = nil; messages[site] = nil }
        settings = next
    }
    func refresh(_ site: LabSite) async {
        guard loading.insert(site).inserted else { return }
        let original = connection(site)
        defer {
            loading.remove(site)
            if connection(site) != original { Task { await refresh(site) } }
        }
        messages[site] = nil
        do {
            let result = try await LabProcess.request(LabSnapshot.self, site: site, settings: settingsURL)
            guard connection(site) == original else { return }
            snapshots[site] = result
            try JSONEncoder().encode(LabCache(settings: original, snapshot: result)).write(to: cacheURL(site), options: .atomic)
        } catch {
            if connection(site) == original { messages[site] = error.localizedDescription }
        }
    }
    func generate(_ local: LocalTask, prompt: String) async throws -> LocalReply {
        if let generateOverride { return try await generateOverride(local, prompt) }
        return try await LabProcess.request(LocalReply.self, site: local.site, task: local, prompt: prompt, settings: settingsURL)
    }
    func installConnection(plugin: Bool) async {
        guard !installing else { return }
        guard let cli = CodexAccount.executable else {
            installationMessage = "Codex CLI bulunamadı. ChatGPT ayarlarında MCP sunucusu ekleyip aşağıdaki komut yolunu seç."
            return
        }
        installing = true
        defer { installing = false }
        let command = mcpCommand.path
        let marketplace = LabProcess.resources.deletingLastPathComponent().deletingLastPathComponent().path
        do {
            let message = try await Task.detached(priority: .utility) {
                if plugin {
                    let (_, bytes) = try LabProcess.run(cli, ["plugin", "marketplace", "list", "--json"])
                    let listing = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
                    let sources = listing?["marketplaces"] as? [[String: Any]] ?? []
                    let previous = sources.first { $0["name"] as? String == "kuyruk-lab" }?["root"] as? String
                    if let previous, previous != marketplace && !previous.hasSuffix("/Kuyruk.app/Contents/Resources/KuyrukPlugins") {
                        throw QueueError("kuyruk-lab adı başka bir eklenti kaynağına bağlı. ChatGPT eklenti ayarlarını kontrol et.")
                    }
                    if previous != marketplace {
                        let (added, info) = try LabProcess.run(cli, ["plugin", "marketplace", "add", marketplace], mergeErrors: true)
                        guard added == 0 else { throw QueueError("Kuyruk eklenti kaynağı eklenemedi. " + String(String(decoding: info, as: UTF8.self).suffix(350))) }
                    }
                    let (installed, status) = try LabProcess.run(cli, ["plugin", "add", "kuyruk-yerel@kuyruk-lab"], mergeErrors: true)
                    guard installed == 0 else { throw QueueError("Kuyruk eklentisi kurulamadı. " + String(String(decoding: status, as: UTF8.self).suffix(350))) }
                    return "Kuyruk eklentisi kuruldu. Yeni bir yerel Desktop sohbetinde @ ile Kuyruk Yerel Modeller’i seç."
                }
                let (result, bytes) = try LabProcess.run(cli, ["mcp", "get", "kuyruk-yerel", "--json"])
                if result == 0, let config = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
                   let transport = config["transport"] as? [String: Any], let existing = transport["command"] as? String {
                    if existing == command { return "Kuyruk bağlantısı kayıtlı. ChatGPT Desktop’ta yeni bir yerel sohbet aç." }
                    if !existing.hasSuffix("/Kuyruk.app/Contents/Resources/KuyrukPlugins/plugins/kuyruk-yerel/kuyruk-mcp") {
                        throw QueueError("kuyruk-yerel adı başka bir MCP komutuna bağlı. ChatGPT’nin MCP ayarlarından bu kaydı kontrol et.")
                    }
                }
                let (status, output) = try LabProcess.run(cli, ["mcp", "add", "kuyruk-yerel", "--", command], mergeErrors: true)
                guard status == 0 else { throw QueueError("Bağlantı kaydedilemedi. " + String(String(decoding: output, as: UTF8.self).suffix(350))) }
                return "Kuyruk bağlantısı eklendi. ChatGPT Desktop’ı yeniden başlatıp yeni bir yerel Codex sohbeti aç."
            }.value
            installationMessage = message
        } catch { installationMessage = error.localizedDescription }
    }
}
