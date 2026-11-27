import AppKit
import ApplicationServices
import KuyrukCore

enum DesktopIssue: Error {
    case limited(Hold, definitelyUnsent: Bool)
    case inactive
}

@MainActor
final class ChatGPTDesktopDriver: DesktopSending {
    nonisolated static let bundleID = "com.openai.codex"
    enum ModeChoice {
        case paired(AXUIElement)
        case threeWayMenu
    }
    struct Session {
        let target: NSRunningApplication
        let root: AXUIElement
        let window: AXUIElement
        let editor: AXUIElement?
        let destination: Destination
        let chosenControl: ModeChoice?
        var project: DesktopProject? = nil
    }
    static var permitted: Bool { AXIsProcessTrusted() }
    func deliver(_ item: QueueItem, project: KuyrukCore.Group?, check: () throws -> Void, beforePress: () throws -> Void) async throws {
        let ref = project?.desktop
        let folder = ref == nil ? project?.folder : (ref?.roots.count == 1 ? ref?.roots.first : nil)
        var session = try await prepare(item.destination, folder: folder, check: check)
        if let ref { session = try await select(ref, in: session, check: check) }
        try await submit(item.prompt, in: session, check: check, beforePress: beforePress)
    }
    func probe(_ destination: Destination) async throws { _ = try await prepare(destination, folder: nil, check: {}) }
    static func requestPermission() {
        let key = "AXTrustedCheckOptionPrompt"
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if !permitted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    nonisolated static var sessionAvailable: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return info["CGSSessionScreenIsLocked"] as? Bool != true && info[kCGSessionOnConsoleKey as String] as? Bool != false
    }
    func prepare(_ destination: Destination, folder: String?, listingProjects: Bool = false, check: () throws -> Void) async throws -> Session {
        guard Self.permitted else { throw QueueError("ChatGPT Desktop bağlantısı için Kuyruk’a Erişilebilirlik izni ver.") }
        guard Self.sessionAvailable else { throw DesktopIssue.inactive }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else { throw QueueError("Birleşik ChatGPT Desktop bulunamadı.") }
        if destination == .codex, let folder {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw QueueError("Bu projenin Codex klasörü bulunamadı. Projeyi düzenleyip klasörü yeniden seç.")
            }
        }
        try check()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let target = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        guard target.bundleIdentifier == Self.bundleID else { throw QueueError("ChatGPT Desktop açılamadı.") }
        _ = target.activate(options: [])
        let root = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.7)
        _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        for _ in 0..<35 {
            try check()
            if target.isActive, AXRead.element(root, kAXFocusedWindowAttribute) != nil { break }
            try await Task.sleep(for: .milliseconds(160))
        }
        try front(target)
        if let current = AXTree(root), current.hasDialog {
            if current.mode() == destination, let hold = current.limit() {
                throw DesktopIssue.limited(hold, definitelyUnsent: true)
            }
            throw QueueError("ChatGPT’de açık iletişim kutusunu tamamlayıp yeniden dene.")
        }
        let modeKey: CGKeyCode = switch destination { case .chat: 18; case .work: 19; case .codex: 20 }
        try key(modeKey, flags: .maskControl, target: target)
        try await Task.sleep(for: .milliseconds(400))
        try check()
        try front(target)
        if destination == .codex, let folder {
            var link = URLComponents()
            link.scheme = "codex"
            link.host = "threads"
            link.path = "/new"
            link.queryItems = [URLQueryItem(name: "path", value: folder)]
            guard let deepLink = link.url else { throw QueueError("Codex proje bağlantısı oluşturulamadı.") }
            _ = try await NSWorkspace.shared.open([deepLink], withApplicationAt: url, configuration: config)
        } else if destination == .codex {
            // New standalone local chat. Cmd-N in Codex can open Quick Chat.
            try key(31, flags: [.maskCommand, .maskAlternate], target: target)
        } else {
            try key(45, flags: .maskCommand, target: target)
        }
        try await Task.sleep(for: .milliseconds(350))

        var chosenControl: ModeChoice?
        var triedMenu = false
        var lastIssue = "Yeni sohbetin yazı alanı bulunamadı."
        for attempt in 0..<24 {
            try check()
            try front(target)
            guard let tree = AXTree(root) else { try await Task.sleep(for: .milliseconds(200)); continue }
            if tree.hasDialog {
                if tree.mode() == destination, let hold = tree.limit() { throw DesktopIssue.limited(hold, definitelyUnsent: true) }
                throw QueueError("ChatGPT bir seçim bekliyor. Açık iletişim kutusunu kontrol et.")
            }
            let observed = tree.mode()
            if observed != destination, chosenControl == nil, let choice = tree.modeChoice(destination) {
                if AXUIElementPerformAction(choice.element, kAXPressAction as CFString) == .success {
                    chosenControl = .paired(choice.element)
                    try await Task.sleep(for: .milliseconds(300))
                    continue
                }
            }
            let verified = verifiedMode(destination, tree: tree, chosenControl: chosenControl)
            if !verified {
                lastIssue = "\(destination.name) seçimi doğrulanamadı. ChatGPT’de varsayılan mod kısayollarını ve açık modu kontrol et."
                if attempt >= 3, !triedMenu, let switcher = tree.modeSwitcher {
                    triedMenu = true
                    if AXUIElementPerformAction(switcher.element, kAXPressAction as CFString) == .success {
                        try await Task.sleep(for: .milliseconds(300))
                        try check()
                        try front(target)
                        if let menu = AXTree(root), CFEqual(tree.window, menu.window) {
                            if let choice = menu.globalMenuChoice(destination),
                               AXUIElementPerformAction(choice.element, kAXPressAction as CFString) == .success {
                                chosenControl = .threeWayMenu
                            } else if menu.nodes.contains(where: { $0.role == "AXMenu" || $0.htmlRole == "menu" }) {
                                try key(53, flags: [], target: target)
                            }
                        }
                    }
                }
            } else if listingProjects {
                return Session(target: target, root: root, window: tree.window, editor: nil,
                               destination: destination, chosenControl: chosenControl)
            } else if let hold = tree.limit() {
                throw DesktopIssue.limited(hold, definitelyUnsent: true)
            } else if tree.isGenerating || tree.hasEarlierMessages {
                lastIssue = "Boş bir sohbet açılamadı. ChatGPT’nin yeni sohbet kısayolunu kontrol et."
            } else if let index = tree.composer(in: root) {
                let editor = tree.nodes[index]
                if DesktopEvidence.normalizedText(editor.textValue).isEmpty {
                    _ = AXUIElementSetAttributeValue(editor.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    return Session(target: target, root: root, window: tree.window, editor: editor.element,
                                   destination: destination, chosenControl: chosenControl)
                }
                lastIssue = "Yeni sohbetin yazı alanında bir taslak var. Kaydet veya temizle ve tekrar dene."
            }
            try await Task.sleep(for: .milliseconds(230))
        }
        throw QueueError(lastIssue)
    }

    func submit(_ prompt: String, in session: Session, check: () throws -> Void, beforePress: () throws -> Void) async throws {
        try check()
        var (tree, index) = try current(session)
        guard DesktopEvidence.normalizedText(tree.nodes[index].textValue).isEmpty else { throw QueueError("ChatGPT’deki taslak değişti.") }
        let focus = AXRead.element(session.root, kAXFocusedUIElementAttribute)
        guard let focus, let editor = session.editor, CFEqual(focus, editor) else { throw QueueError("Odak ChatGPT mesaj alanında değil.") }
        let paste = try ClipboardLease(text: prompt)
        defer { paste.restore() }
        try key(9, flags: .maskCommand, target: session.target)
        let expected = DesktopEvidence.normalizedText(prompt)
        var button: AXNode?
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(170))
            try check()
            (tree, index) = try current(session)
            if DesktopEvidence.normalizedText(tree.nodes[index].textValue) == expected,
               let found = tree.sendButton(near: index) { button = found; break }
        }
        paste.restore()
        guard let button else {
            throw QueueError("Görev metni ve Gönder düğmesi birlikte doğrulanamadı. ChatGPT’deki taslağı kontrol et.")
        }
        // No suspension between the durable write-ahead marker and this single AXPress.
        try check()
        try front(session.target)
        try beforePress()
        guard AXUIElementPerformAction(button.element, kAXPressAction as CFString) == .success else {
            throw QueueError("Gönder düğmesinin sonucu doğrulanamadı. Sohbeti kontrol et.")
        }
        var positiveSince: ContinuousClock.Instant?
        let deadline = ContinuousClock.now.advanced(by: .seconds(14))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(300))
            try front(session.target)
            guard let updated = AXTree(session.root), CFEqual(updated.window, session.window) else { continue }
            let field = updated.composer(in: session.root)
            if let hold = updated.limit() {
                let retained = field.map { DesktopEvidence.normalizedText(updated.nodes[$0].textValue) == expected } ?? false
                let unsent = !updated.isGenerating && !updated.echoed(prompt, editor: field)
                    && (retained || Limits.explicitlyUnsent(hold.reason))
                throw DesktopIssue.limited(hold, definitelyUnsent: unsent)
            }
            if updated.hasDialog { positiveSince = nil; continue }
            let empty = field.map { DesktopEvidence.normalizedText(updated.nodes[$0].textValue).isEmpty } ?? false
            let acknowledged = empty && (updated.isGenerating || updated.echoed(prompt, editor: field))
            if acknowledged {
                if let positiveSince, positiveSince.duration(to: .now) >= .seconds(1) { return }
                if positiveSince == nil { positiveSince = .now }
            } else { positiveSince = nil }
        }
        throw QueueError("Masaüstünden gönderim doğrulaması alınamadı. Sohbeti kontrol ederek görevi sonuçlandır.")
    }
    func verifiedMode(_ want: Destination, tree: AXTree, chosenControl: ModeChoice?) -> Bool {
        if let observed = tree.mode() { return observed == want }
        if case .paired(let element) = chosenControl, let choice = tree.modeChoice(want), CFEqual(choice.element, element) { return true }
        if case .threeWayMenu = chosenControl, want == .chat,
           tree.modeSwitcher?.labels.contains(where: { DesktopEvidence.currentModeName(label: $0) == "chatgpt" }) == true { return true }
        // The Codex-specific accessible composer description is independent of the switcher's layout.
        return want == .codex && tree.nodes.contains { n in
            n.isField && ([n.placeholder] + n.labels).contains { $0.folded.contains("ask codex") || $0.folded.contains("codex'e istedigin") }
        }
    }
    private func current(_ session: Session) throws -> (AXTree, Int) {
        try front(session.target)
        guard let tree = AXTree(session.root), CFEqual(tree.window, session.window),
              verifiedMode(session.destination, tree: tree, chosenControl: session.chosenControl) else {
            throw QueueError("Masaüstü sohbeti değişti. Görev sırada bekliyor.")
        }
        if let hold = tree.limit() { throw DesktopIssue.limited(hold, definitelyUnsent: true) }
        if let project = session.project, !tree.confirmsProject(project) {
            throw QueueError("“\(project.name)” proje bağlamı değişti. Görev sırada bekliyor.")
        }
        guard !tree.hasDialog, let editor = session.editor, let index = tree.composer(in: session.root), CFEqual(tree.nodes[index].element, editor),
              !tree.isGenerating, !tree.hasEarlierMessages else { throw QueueError("Yazı alanı değişti. Görev sırada bekliyor.") }
        return (tree, index)
    }
    func front(_ target: NSRunningApplication) throws {
        guard Self.sessionAvailable else { throw DesktopIssue.inactive }
        guard target.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else {
            throw QueueError("Ön plandaki uygulama değişti. ChatGPT’yi açıp tekrar dene.")
        }
    }
    func key(_ code: CGKeyCode, flags: CGEventFlags, target: NSRunningApplication) throws {
        try front(target)
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            throw QueueError("Masaüstü kısayolu oluşturulamadı.")
        }
        down.flags = flags
        up.flags = flags
        down.postToPid(target.processIdentifier)
        up.postToPid(target.processIdentifier)
    }
}

@MainActor
final class ClipboardLease {
    let board = NSPasteboard.general
    var saved: [NSPasteboardItem] = []
    var change: Int?
    init(text: String) throws {
        // Resolve promised representations before taking the clipboard. Never replace an unreadable item.
        let original = board.changeCount
        for item in board.pasteboardItems ?? [] {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    throw QueueError("Panodaki öğe korunamadı. Panoyu değiştirdikten sonra tekrar dene.")
                }
            }
            saved.append(copy)
        }
        guard board.changeCount == original else { throw QueueError("Pano değişti. Tekrar dene.") }
        board.clearContents()
        change = board.changeCount
        if !board.setString(text, forType: .string) { restore(); throw QueueError("Görev metni panoya yazılamadı.") }
        change = board.changeCount
    }
    func restore() {
        guard let change else { return }
        self.change = nil
        if board.changeCount == change {
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
        }
    }
}
