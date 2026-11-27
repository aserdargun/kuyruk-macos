import Foundation

public enum LabSite: String, Codable, CaseIterable, Identifiable, Sendable {
    case cachyos
    case macLab = "mac-lab"
    public var id: Self { self }
    public var name: String { self == .cachyos ? "CachyOS" : "mac-lab" }
    public var disk: String { self == .cachyos ? "kingston-data" : "kioxia-data" }
}

public struct LocalTask: Codable, Equatable, Sendable {
    public var site: LabSite
    public var model: String
    public var name: String
    public var share: Bool
    public init(site: LabSite, model: String, name: String, share: Bool = false) {
        self.site = site
        self.model = model
        self.name = name
        self.share = share
    }
    public func usesSameModel(as other: LocalTask?) -> Bool { site == other?.site && model == other?.model }
}

public struct LocalReply: Codable, Equatable, Sendable {
    public let answer, engine, name: String
    public init(answer: String, engine: String, name: String) { self.answer = answer; self.engine = engine; self.name = name }
}

extension QueueItem {
    public var needsDesktop: Bool { local.map { $0.share && localReply != nil } ?? true }
    public var runningTarget: String {
        if let local, localReply == nil || !local.share { return "\(local.site.name) · \(local.name)" }
        return destination.name
    }
    public var desktopSubmission: QueueItem {
        guard let local, local.share, let result = localReply else { return self }
        var copy = self
        let quoted = result.answer.components(separatedBy: .newlines).map { "> " + $0 }.joined(separator: "\n")
        copy.prompt = """
        Bu görevi \(local.site.name) üzerindeki \(result.name) modeli \(result.engine) ile çalıştırdı. Aşağıdaki yanıtı bu sohbetin proje kaydına ekle.

        Görev
        \(prompt)

        Yerel modelin yanıtı
        \(quoted)
        """
        return copy
    }
}
