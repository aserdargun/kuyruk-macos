import Foundation

public struct DesktopProject: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case local, cloud }
    public var kind: Kind
    public var key: String
    public var name: String
    public var roots: [String]
    public var pinned: Bool
    public var available: Bool
    public var id: String { "\(kind.rawValue)/\(key)" }
    public init(kind: Kind, key: String, name: String, roots: [String] = [], pinned: Bool = false, available: Bool = true) {
        self.kind = kind
        self.key = key
        self.name = name
        self.roots = roots
        self.pinned = pinned
        self.available = available
    }
    public func supports(_ mode: Destination) -> Bool { kind == .local ? mode != .chat : mode != .codex }
    public static func nameKey(_ name: String) -> String { "name:" + name.trimmed.precomposedStringWithCanonicalMapping }
}

public enum DesktopLocalProjects {
    private struct Record: Decodable { let id: String?; let name: String; let rootPaths: [String] }
    private struct Preferences: Decodable {
        var local: [String: Record]?
        var order: [String]?
        var pinned: [String]?
        var legacyRoots: [String]?
        var legacyLabels: [String: String]?
        enum CodingKeys: String, CodingKey {
            case local = "local-projects", order = "project-order", pinned = "pinned-project-ids"
            case legacyRoots = "electron-saved-workspace-roots", legacyLabels = "electron-workspace-root-labels"
        }
    }
    public static func read(from url: URL) throws -> [DesktopProject] {
        try decode(Data(contentsOf: url))
    }
    public static func decode(_ data: Data) throws -> [DesktopProject] {
        let prefs = try JSONDecoder().decode(Preferences.self, from: data)
        if let records = prefs.local {
            let pinned = Set(prefs.pinned ?? [])
            var visited = Set<String>()
            let extras = records.keys.sorted { (records[$0]?.name ?? $0, $0) < (records[$1]?.name ?? $1, $1) }
            return ((prefs.order ?? []) + extras).compactMap { key in
                guard visited.insert(key).inserted, let r = records[key], !r.name.trimmed.isEmpty else { return nil }
                return DesktopProject(kind: .local, key: r.id ?? key, name: r.name.trimmed,
                                      roots: r.rootPaths.filter { $0.hasPrefix("/") }, pinned: pinned.contains(key))
            }
        }
        guard let paths = prefs.legacyRoots else { throw QueueError("Desktop’ın yerel proje listesi bu dosyada bulunamadı.") }
        var seen = Set<String>()
        return paths.filter { $0.hasPrefix("/") && seen.insert($0).inserted }.map { path in
            DesktopProject(kind: .local, key: "path:" + path, name: prefs.legacyLabels?[path] ?? URL(fileURLWithPath: path).lastPathComponent, roots: [path])
        }
    }
}

extension QueueData {
    /// Match source identities, never a user-created group's name. Preserve associations when a source disappears.
    public mutating func updateCatalog(_ discoveries: [DesktopProject], kind: DesktopProject.Kind, complete: Bool) {
        var seen = Set<String>()
        let incoming = discoveries.filter { $0.kind == kind && !$0.key.isEmpty && !$0.name.trimmed.isEmpty && seen.insert($0.id).inserted }
        let previous = projects.filter { $0.desktop?.kind == kind }
        var used = Set<UUID>()
        var merged = incoming.map { project -> Group in
            var match = previous.first { $0.desktop?.id == project.id }
            // Older desktop releases identified a local project by folder. Upgrade only an unambiguous legacy link.
            if match == nil && kind == .local, !project.key.hasPrefix("path:"), !project.roots.isEmpty {
                let prior = previous.filter { entry in
                    entry.desktop?.key.hasPrefix("path:") == true && entry.desktop?.roots == project.roots && !used.contains(entry.id)
                }
                if prior.count == 1 && incoming.filter({ $0.roots == project.roots }).count == 1 { match = prior[0] }
            }
            var group = match ?? Group(name: project.name)
            used.insert(group.id)
            group.name = project.name
            group.desktop = project
            return group
        }
        for var prior in previous where !used.contains(prior.id) {
            if complete {
                guard items.contains(where: { $0.projectID == prior.id }) else { continue }
                prior.desktop?.available = false
            }
            merged.append(prior)
        }
        let local = kind == .local ? merged : projects.filter { $0.desktop?.kind == .local }
        let cloud = kind == .cloud ? merged : projects.filter { $0.desktop?.kind == .cloud }
        projects = projects.filter { $0.desktop == nil } + cloud + local
    }

    public func checkedProject(for item: QueueItem) throws -> Group? {
        guard let id = item.projectID else { return nil }
        guard let group = projects.first(where: { $0.id == id }) else { throw QueueError("Seçilen proje artık bulunamıyor. Görevden tekrar proje seç.") }
        if let project = group.desktop, item.local?.share != false {
            guard project.available else { throw QueueError("“\(project.name)” artık seçilebilir değil. Projeleri yenile veya görev için başka proje seç.") }
            guard project.supports(item.destination) else { throw QueueError("“\(project.name)” bu hedefte kullanılamıyor. Projeyi veya modu değiştir.") }
        }
        return group
    }
}
