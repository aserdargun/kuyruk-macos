import Foundation

public enum Destination: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex, chat, work
    public var id: Self { self }
    public var name: String {
        switch self { case .codex: "Codex"; case .chat: "ChatGPT Chat"; case .work: "ChatGPT Work" }
    }
}

public enum TaskPhase: String, Codable, Sendable {
    case queued, preparing, submitting, review, sent
}

public enum GroupKind: String, CaseIterable, Identifiable { case project, category; public var id: Self { self } }

public struct Group: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var folder: String?
    public var desktop: DesktopProject?
    public init(id: UUID = UUID(), name: String, folder: String? = nil) {
        self.id = id
        self.name = name
        self.folder = folder
    }
}

public struct QueueItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var prompt: String
    public var destination: Destination
    public var projectID: UUID?
    public var categoryIDs: Set<UUID>
    public let createdAt: Date
    public var sentAt: Date?
    public var phase: TaskPhase = .queued
    public var note: String?
    public var local: LocalTask?
    public var localReply: LocalReply?

    public init(id: UUID = UUID(), title: String = "", prompt: String = "", destination: Destination = .work,
                projectID: UUID? = nil, categoryIDs: Set<UUID> = [], createdAt: Date = .now) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.destination = destination
        self.projectID = projectID
        self.categoryIDs = categoryIDs
        self.createdAt = createdAt
    }
    public var displayTitle: String {
        if !title.trimmed.isEmpty { return title.trimmed }
        return String((prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt).trimmed.prefix(80))
    }
}

public enum HoldSource: String, Codable, Sendable { case manual, desktop, codexAccount }

public struct Hold: Equatable, Codable, Sendable {
    public var until: Date?
    public var source: HoldSource
    public var reason: String
    public init(until: Date?, source: HoldSource, reason: String) {
        self.until = until
        self.source = source
        self.reason = reason
    }
    public func applies(at now: Date) -> Bool { until.map { $0 > now } ?? true }
}

public struct QueueData: Codable, Equatable {
    public static let currentVersion = 3
    public var version = Self.currentVersion
    public var items: [QueueItem] = []
    public var projects: [Group] = []
    public var categories: [Group] = []
    public var holds: [Destination: Hold] = [:]
    public var automatic = false
    public var readCodexQuota = true
    public init() {}

    // Order in this array is the dispatch order. A view filter never becomes scheduling input.
    public var head: QueueItem? { items.first { $0.phase != .sent } }
    public func next(at now: Date) -> QueueItem? {
        guard let head, head.phase == .queued, !head.needsDesktop || holds[head.destination]?.applies(at: now) != true else { return nil }
        return head
    }

    public mutating func put(_ item: QueueItem) throws {
        guard !item.prompt.trimmed.isEmpty else { throw QueueError("Görev metni boş olamaz.") }
        if let local = item.local, local.model.isEmpty || local.name.isEmpty || item.prompt.count > 120000 {
            throw QueueError("Envanterden bir model seç ve 120.000 karakteri aşmayan bir görev yaz.")
        }
        var edited = item
        _ = try checkedProject(for: item)
        edited.categoryIDs.formIntersection(categories.map(\.id))
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            guard items[index].phase == .queued else { throw QueueError("Yalnızca sıradaki görev düzenlenebilir.") }
            var original = items[index]
            if original.prompt != edited.prompt || edited.local?.usesSameModel(as: original.local) != true {
                original.localReply = nil
            }
            original.local = edited.local
            original.title = edited.title
            original.prompt = edited.prompt
            original.destination = edited.destination
            original.projectID = edited.projectID
            original.categoryIDs = edited.categoryIDs
            original.note = nil
            items[index] = original
        } else {
            edited.phase = .queued
            edited.localReply = nil
            edited.sentAt = nil
            edited.note = nil
            items.append(edited)
        }
    }

    public func neighbor(of id: UUID, offset: Int) -> UUID? {
        let waiting = items.filter { $0.phase == .queued }
        guard [-1, 1].contains(offset), let index = waiting.firstIndex(where: { $0.id == id }),
              waiting.indices.contains(index + offset) else { return nil }
        return waiting[index + offset].id
    }
    public mutating func move(_ id: UUID, offset: Int) {
        guard let other = neighbor(of: id, offset: offset),
              let i = items.firstIndex(where: { $0.id == id }),
              let j = items.firstIndex(where: { $0.id == other }) else { return }
        items.swapAt(i, j)
    }
    public mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id && [.queued, .sent, .review].contains($0.phase) }
    }

    public mutating func transition(_ id: UUID, from: TaskPhase, to: TaskPhase, note: String? = nil, at now: Date = .now) throws {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].phase == from else {
            throw QueueError("Görevin durumu değişti.")
        }
        items[i].phase = to
        items[i].note = note
        if to == .sent { items[i].sentAt = now }
    }
    public mutating func recoverInterruptedSend() {
        for i in items.indices {
            switch items[i].phase {
            case .preparing:
                items[i].phase = .queued
            case .submitting:
                items[i].phase = .review
                items[i].note = "Gönderim sırasında uygulama kapandı. Yeniden göndermeden önce sohbeti kontrol et."
                automatic = false
            default: break
            }
        }
    }
    public func groups(_ kind: GroupKind) -> [Group] { kind == .project ? projects : categories }
    public mutating func saveGroup(_ group: Group, kind: GroupKind) throws {
        var value = group
        value.name = group.name.trimmed
        guard !value.name.isEmpty else { throw QueueError("Bir ad gir.") }
        var list = groups(kind)
        guard value.desktop == nil && !list.contains(where: { $0.id == value.id && $0.desktop != nil }) else {
            throw QueueError("Bu proje ChatGPT Desktop üzerinden düzenlenir.")
        }
        guard !list.contains(where: { $0.desktop == nil && $0.id != value.id && $0.name.compare(value.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else {
            throw QueueError("Bu ad zaten kullanılıyor.")
        }
        if kind == .category { value.folder = nil }
        if let i = list.firstIndex(where: { $0.id == value.id }) { list[i] = value } else { list.append(value) }
        if kind == .project { projects = list } else { categories = list }
    }
    public mutating func removeGroup(_ id: UUID, kind: GroupKind) {
        if kind == .project {
            guard projects.first(where: { $0.id == id })?.desktop == nil else { return }
            projects.removeAll { $0.id == id }
            for i in items.indices where items[i].projectID == id { items[i].projectID = nil }
        } else {
            categories.removeAll { $0.id == id }
            for i in items.indices { items[i].categoryIDs.remove(id) }
        }
    }
    public func visible(history: Bool, destination: Destination?, project: UUID?, category: UUID?, search: String) -> [QueueItem] {
        let query = search.trimmed
        let values = items.filter { item in
            (item.phase == .sent) == history &&
            (destination == nil || (item.local?.share != false && item.destination == destination)) &&
            (project == nil || item.projectID == project) &&
            (category.map { item.categoryIDs.contains($0) } ?? true) &&
            (query.isEmpty || item.title.localizedStandardContains(query) || item.prompt.localizedStandardContains(query))
        }
        return history ? values.sorted { ($0.sentAt ?? $0.createdAt) > ($1.sentAt ?? $1.createdAt) } : values
    }
}

public struct QueueError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
public extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var folded: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ı", with: "i").lowercased()
    }
}
