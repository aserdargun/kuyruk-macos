import AppKit
import ApplicationServices
import KuyrukCore

struct CloudProjectList {
    let projects: [DesktopProject]
    let complete: Bool
}

extension ChatGPTDesktopDriver {
    func cloudProjects() async throws -> CloudProjectList {
        let returnToKuyruk = NSRunningApplication.current.isActive
        defer {
            if returnToKuyruk && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID {
                NSRunningApplication.current.activate(options: [])
            }
        }
        let session = try await prepare(.chat, folder: nil, listingProjects: true, check: {})
        defer { dismissProjectMenu(in: session) }
        let sidebar = AXTree(session.root)?.sidebarProjectHomes() ?? []
        var tree: AXTree
        var menu: ProjectMenu
        do { (tree, menu) = try await openProjects(session, check: {}) }
        catch {
            try front(session.target)
            guard !sidebar.isEmpty, !(error is CancellationError) else { throw error }
            let links = sidebar.compactMap { row in row.key.map { DesktopProject(kind: .cloud, key: $0, name: row.name) } }
            return CloudProjectList(projects: links, complete: false)
        }
        if let i = menu.search, !tree.nodes[i].textValue.isEmpty {
            (tree, menu) = try await filter("", in: tree.nodes[i], session: session, check: {})
        }
        var fromStart = true
        if let i = menu.scrollbar {
            let bar = tree.nodes[i].element
            let position = (AXRead.value(bar, kAXValueAttribute) as? NSNumber)?.doubleValue
            if (position ?? 1) > 0.001 {
                fromStart = false
                if AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: 0)) == .success {
                    try await Task.sleep(for: .milliseconds(220))
                    (tree, menu) = try await readMenu(session, check: {})
                    fromStart = ((AXRead.value(bar, kAXValueAttribute) as? NSNumber)?.doubleValue ?? 1) <= 0.001
                }
            }
        }
        var order: [String] = []
        var projects: [String: DesktopProject] = [:]
        for _ in 0..<80 {
            var nameCounts: [String: Int] = [:]
            for row in menu.options where row.kind != .local {
                let sameName = sidebar.filter { $0.name == row.name }
                let stable = row.key ?? (sameName.count == 1 && menu.options.filter({ $0.name == row.name }).count == 1 ? sameName[0].key : nil)
                let key = stable ?? DesktopProject.nameKey(row.name)
                nameCounts[key, default: 0] += 1
                if projects[key] == nil { order.append(key) }
                let ambiguous = stable == nil && (nameCounts[key, default: 0] > 1 || sameName.count > 1 || projects[key]?.available == false)
                projects[key] = DesktopProject(kind: .cloud, key: key, name: row.name, available: !ambiguous)
            }
            switch try await nextPage(tree, menu: menu, session: session, check: {}) {
            case .end: return CloudProjectList(projects: order.compactMap { projects[$0] }, complete: fromStart)
            case .stalled: return CloudProjectList(projects: order.compactMap { projects[$0] }, complete: false)
            case .page(let nextTree, let nextMenu): (tree, menu) = (nextTree, nextMenu)
            }
        }
        return CloudProjectList(projects: order.compactMap { projects[$0] }, complete: false)
    }

    func select(_ project: DesktopProject, in session: Session, check: () throws -> Void) async throws -> Session {
        guard project.available, project.supports(session.destination) else { throw QueueError("Bu proje seçilen modda kullanılamıyor.") }
        if project.kind == .local && session.destination == .codex && project.roots.count == 1,
           let tree = AXTree(session.root), tree.confirmsLocalRoot(project) {
            var verified = session
            verified.project = project
            return verified
        }
        do {
            var (tree, menu) = try await openProjects(session, check: check)
            // Searching the native picker also brings virtualized rows into view.
            if let field = menu.search {
                (tree, menu) = try await filter(project.name, in: tree.nodes[field], session: session, check: check)
            }
            for _ in 0..<80 {
                if let choice = try menu.choice(for: project, truncated: tree.truncated) {
                    try check()
                    try front(session.target)
                    guard AXUIElementPerformAction(tree.nodes[choice.node].element, kAXPressAction as CFString) == .success else {
                        throw QueueError("ChatGPT, “\(project.name)” proje seçimini kabul etmedi.")
                    }
                    return try await verifySelection(project, session: session, check: check)
                }
                guard case .page(let nextTree, let nextMenu) = try await nextPage(tree, menu: menu, session: session, check: check) else { break }
                (tree, menu) = (nextTree, nextMenu)
            }
            throw QueueError("“\(project.name)” etkin Desktop hesabında bulunamadı. Projeleri yenileyip görevi kontrol et.")
        } catch {
            dismissProjectMenu(in: session)
            // A project-home link with the exact stored ID is a second route on Desktop versions with a different picker.
            guard project.kind == .cloud, !project.key.hasPrefix("name:"), !(error is CancellationError) else { throw error }
            try check()
            try front(session.target)
            for _ in 0..<6 {
                if let current = AXTree(session.root), CFEqual(current.window, session.window), !current.hasDialog,
                   current.projectMenu() == nil, verifiedMode(session.destination, tree: current, chosenControl: session.chosenControl) {
                    guard let home = current.sidebarProjectHomes().first(where: { $0.key == project.key }),
                          AXUIElementPerformAction(current.nodes[home.node].element, kAXPressAction as CFString) == .success else { throw error }
                    return try await verifySelection(project, session: session, check: check)
                }
                try await Task.sleep(for: .milliseconds(100))
                try check()
                try front(session.target)
            }
            throw error
        }
    }
    private func filter(_ term: String, in editor: AXNode, session: Session, check: () throws -> Void) async throws -> (AXTree, ProjectMenu) {
        try check()
        try front(session.target)
        _ = AXUIElementSetAttributeValue(editor.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard let focus = AXRead.element(session.root, kAXFocusedUIElementAttribute), CFEqual(focus, editor.element) else {
            throw QueueError("Proje arama alanı doğrulanamadı.")
        }
        if editor.textValue != term {
            if !editor.textValue.isEmpty { try key(0, flags: .maskCommand, target: session.target) }
            let copy = term.isEmpty ? nil : try ClipboardLease(text: term)
            defer { copy?.restore() }
            try key(term.isEmpty ? 51 : 9, flags: term.isEmpty ? [] : .maskCommand, target: session.target)
            var matched = false
            for _ in 0..<16 {
                try await Task.sleep(for: .milliseconds(100))
                try check()
                try front(session.target)
                if (AXRead.value(editor.element, kAXValueAttribute) as? String) == term { matched = true; break }
            }
            guard matched else { throw QueueError("ChatGPT proje aramasını doğrulayamadı.") }
        }
        try await Task.sleep(for: .milliseconds(350))
        return try await readMenu(session, check: check)
    }

    private func verifySelection(_ project: DesktopProject, session: Session, check: () throws -> Void) async throws -> Session {
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(150))
            try check()
            try front(session.target)
            guard let tree = AXTree(session.root), CFEqual(tree.window, session.window), tree.projectMenu() == nil, !tree.hasDialog,
                  verifiedMode(session.destination, tree: tree, chosenControl: session.chosenControl),
                  !tree.hasEarlierMessages, !tree.isGenerating, tree.confirmsProject(project),
                  let i = tree.composer(in: session.root), DesktopEvidence.normalizedText(tree.nodes[i].textValue).isEmpty else { continue }
            let editor = tree.nodes[i].element
            _ = AXUIElementSetAttributeValue(editor, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            return Session(target: session.target, root: session.root, window: tree.window, editor: editor,
                           destination: session.destination, chosenControl: session.chosenControl, project: project)
        }
        throw QueueError("ChatGPT yazı alanında “\(project.name)” projesi doğrulanamadı. Görev sırada bekliyor.")
    }
    private func readMenu(_ session: Session, attempts: Int = 20, check: () throws -> Void) async throws -> (AXTree, ProjectMenu) {
        for _ in 0..<attempts {
            try check()
            try front(session.target)
            guard let tree = AXTree(session.root), CFEqual(tree.window, session.window) else { throw QueueError("ChatGPT penceresi değişti.") }
            if let menu = tree.projectMenu(), !menu.loading, !menu.options.isEmpty || menu.empty { return (tree, menu) }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw QueueError("Desktop proje seçicisi okunamadı. ChatGPT’de hesabını ve proje seçicisi kısayolunu kontrol et.")
    }
    private func openProjects(_ session: Session, check: () throws -> Void) async throws -> (AXTree, ProjectMenu) {
        try check()
        try front(session.target)
        guard let initial = AXTree(session.root), CFEqual(initial.window, session.window), !initial.hasDialog else {
            throw QueueError("Proje seçmek için ChatGPT’deki açık iletişim kutusunu kapat.")
        }
        if let trigger = initial.projectTrigger() {
            _ = AXUIElementPerformAction(initial.nodes[trigger].element, kAXPressAction as CFString)
        } else { try key(31, flags: [.maskCommand, .maskAlternate, .maskShift], target: session.target) }
        do { return try await readMenu(session, attempts: 16, check: check) }
        catch {
            try check()
            try front(session.target)
            guard let tree = AXTree(session.root), CFEqual(tree.window, session.window), !tree.hasDialog, tree.projectMenu() == nil else { throw error }
            if let button = tree.composerTools(),
               AXUIElementPerformAction(tree.nodes[button].element, kAXPressAction as CFString) == .success {
                try await Task.sleep(for: .milliseconds(240))
                try check()
                try front(session.target)
                if let popup = AXTree(session.root), CFEqual(popup.window, session.window), let i = popup.projectTrigger() {
                    _ = AXUIElementPerformAction(popup.nodes[i].element, kAXPressAction as CFString)
                    return try await readMenu(session, check: check)
                }
            } else if initial.projectTrigger() != nil {
                try key(31, flags: [.maskCommand, .maskAlternate, .maskShift], target: session.target)
                return try await readMenu(session, check: check)
            }
            throw error
        }
    }
    private enum PageStep { case end, stalled, page(AXTree, ProjectMenu) }
    private func nextPage(_ tree: AXTree, menu: ProjectMenu, session: Session, check: () throws -> Void) async throws -> PageStep {
        try check()
        try front(session.target)
        var scrolled = false
        if let i = menu.more {
            guard AXUIElementPerformAction(tree.nodes[i].element, kAXPressAction as CFString) == .success else { return .stalled }
        } else if let i = menu.scrollbar {
            let bar = tree.nodes[i].element
            guard let v = (AXRead.value(bar, kAXValueAttribute) as? NSNumber)?.doubleValue else { return .stalled }
            if v >= 0.999 { return tree.truncated ? .stalled : .end }
            let next = min(1, v + 0.035)
            guard AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: next)) == .success else { return .stalled }
            scrolled = true
        } else { return tree.truncated ? .stalled : .end }
        let original = menu.options.map { [$0.name, $0.key ?? ""] }
        for _ in 0..<16 {
            try await Task.sleep(for: .milliseconds(110))
            try check()
            try front(session.target)
            guard let updated = AXTree(session.root), CFEqual(updated.window, session.window), let found = updated.projectMenu(), !found.loading else { continue }
            if scrolled || found.options.map({ [$0.name, $0.key ?? ""] }) != original || (menu.more != nil && found.more == nil) {
                return .page(updated, found)
            }
        }
        return .stalled
    }
    private func dismissProjectMenu(in session: Session) {
        guard session.target.isActive, let tree = AXTree(session.root), CFEqual(tree.window, session.window), tree.projectMenu() != nil else { return }
        try? key(53, flags: [], target: session.target)
    }
}
