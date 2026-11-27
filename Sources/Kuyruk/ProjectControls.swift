import AppKit
import KuyrukCore

struct ProjectOption {
    let node: Int
    let name: String
    let key: String?
    let kind: DesktopProject.Kind?
    let path: String?

    func match(_ ref: DesktopProject) -> Int {
        if let kind, kind != ref.kind { return 0 }
        if let key, !ref.key.hasPrefix("name:"), !ref.key.hasPrefix("path:") { return key == ref.key ? 3 : 0 }
        if let path, ref.kind == .local { return ref.roots.contains(path) ? 3 : 0 }
        if ref.kind == .cloud && !ref.key.hasPrefix("name:") { return 0 }
        return name == ref.name ? 1 : 0
    }
}

struct ProjectMenu {
    let region: Int
    let options: [ProjectOption]
    let search: Int?
    let more: Int?
    let scrollbar: Int?
    let empty: Bool
    let loading: Bool

    func choice(for project: DesktopProject, truncated: Bool) throws -> ProjectOption? {
        let matches = options.map { ($0, $0.match(project)) }.filter { $0.1 > 0 }
        guard let best = matches.map(\.1).max() else { return nil }
        let choices = matches.filter { $0.1 == best }
        guard choices.count == 1 else {
            throw QueueError("“\(project.name)” adı birden fazla projeyle eşleşiyor. Desktop’ta ayırt edilebilir bir ad kullan veya kimliği görünen projeyi seç.")
        }
        if best == 1 && (more != nil || scrollbar != nil || truncated) {
            throw QueueError("“\(project.name)” için tekil proje kimliği doğrulanamadı. Desktop proje listesini yenile.")
        }
        return choices[0].0
    }
}

extension AXTree {
    private static let searches = ["search projects", "search for a project", "find a project", "proje ara", "projelerde ara", "projeleri ara"]
    private static let triggers = ["choose project", "choose a project", "select project", "select a project", "change project",
                                  "work in a project", "start a chat in a project", "open project picker", "change project for this chat",
                                  "proje sec", "projeni sec", "bir proje sec", "projeyi degistir", "projede calisma", "bir projede calisma",
                                  "bir projede calis", "bir projede sohbet baslat", "bu sohbetin projesini degistir", "sohbet icin bir proje sec"]
    private static let moreProjects = ["load more projects", "show more projects", "show all projects", "load more", "daha fazla proje yukle",
                                       "daha fazla proje goster", "tum projeleri goster", "daha fazla yukle"]
    private static let emptyProjects = ["no projects", "no projects found", "no matching projects", "proje bulunamadi", "eslesen proje yok",
                                        "henuz proje yok"]
    private static let commands = Set(triggers + searches + moreProjects + emptyProjects + [
        "projects", "projeler", "new chat", "yeni sohbet", "recent", "recent projects", "son kullanilanlar", "son projeler",
        "new project", "create project", "create a project", "create new project", "add project", "add local project", "add new project", "new remote project",
        "yeni proje", "yeni proje ekle", "yerel proje ekle", "yeni uzak proje", "proje olustur", "proje yok", "no project",
        "projectless", "without a project", "projesiz", "chatgpt projects", "chatgpt projeleri", "local projects", "yerel projeler",
        "remote projects", "uzak projeler", "pinned", "sabitlenenler", "cancel", "vazgec", "iptal", "close", "kapat",
        "loading projects", "projeler yukleniyor", "retry", "yeniden dene", "projeler yuklenemedi",
        "clear search", "clear", "aramayi temizle", "temizle", "geri", "go back", "back"
    ])

    private func nodeText(_ i: Int) -> [String] { nodes[i].labels + [nodes[i].textValue, nodes[i].placeholder].filter { !$0.isEmpty } }
    private func searchControl(_ i: Int) -> Bool {
        nodes[i].isField && nodeText(i).contains { s in Self.searches.contains { Self.controlName(s).hasPrefix($0) } }
    }
    private static func controlName(_ s: String) -> String { s.trimmed.folded.trimmingCharacters(in: CharacterSet(charactersIn: ".… ")) }
    private static func sectionKind(_ label: String) -> DesktopProject.Kind? {
        switch controlName(label) {
        case "local projects", "local folders", "yerel projeler", "yerel klasorler": return .local
        case "chatgpt projects", "cloud projects", "chatgpt projeleri", "bulut projeleri": return .cloud
        default: return nil
        }
    }
    private static func projectName(in label: String) -> String? {
        guard let colon = label.firstIndex(of: ":") else { return nil }
        let prefix = controlName(String(label[..<colon]))
        guard ["change project", "remove project", "current project", "selected project", "project",
               "projeyi degistir", "projeyi kaldir", "secili proje", "mevcut proje", "proje"].contains(prefix) else { return nil }
        let name = String(label[label.index(after: colon)...]).trimmed
        return name.isEmpty ? nil : name
    }
    private func navigationAncestor(_ i: Int) -> Bool {
        ancestors(i).contains { j in
            nodes[j].subrole == "AXLandmarkNavigation" || nodes[j].htmlRole == "navigation" || nodes[j].identifier.contains("sidebar")
        }
    }
    static func cloudKey(_ link: URL?) -> String? {
        guard let link, link.scheme == "https", link.host?.lowercased() == "chatgpt.com" else { return nil }
        let parts = link.pathComponents
        guard parts.count >= 3, parts[1] == "g", parts[2].hasPrefix("g-p-") else { return nil }
        let slug = String(parts[2].dropFirst(4))
        let pattern = #"^(?:[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}|[a-zA-Z0-9]{12,80})(?=-|$)"#
        guard let r = slug.range(of: pattern, options: .regularExpression) else { return nil }
        return "g-p-" + slug[r].lowercased()
    }
    private func projectKey(_ node: AXNode) -> String? {
        if let key = Self.cloudKey(node.link) { return key }
        let pattern = #"\bg-p-(?:[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}|[a-f0-9]{24,64})\b"#
        return node.identifier.range(of: pattern, options: .regularExpression).map { String(node.identifier[$0]) }
    }
    func projectTrigger() -> Int? {
        let choices = nodes.indices.filter { i in
            (nodes[i].isControl || nodes[i].role == "AXMenuItem") && nodes[i].enabled && !navigationAncestor(i) &&
                nodes[i].labels.contains {
                    let text = Self.controlName($0)
                    return Self.triggers.contains(text) || text.hasPrefix("change project:") || text.hasPrefix("projeyi degistir:")
                }
        }
        return choices.count == 1 ? choices[0] : nil
    }

    func sidebarProjectHomes() -> [ProjectOption] {
        nodes.indices.compactMap { i in
            let node = nodes[i]
            guard node.role == "AXLink", node.enabled, navigationAncestor(i), let url = node.link, let id = Self.cloudKey(url) else { return nil }
            let segments = url.path.split(separator: "/")
            guard segments.count == 2 || (segments.count == 3 && segments[2] == "project") else { return nil }
            let direct = node.labels.first { !$0.trimmed.isEmpty }
            let title = direct ?? nodes.indices.lazy.filter { nodes[$0].role == "AXStaticText" && ancestors($0).contains(i) }
                .compactMap { nodeText($0).first }.first
            guard let name = title?.trimmed, !name.isEmpty else { return nil }
            return ProjectOption(node: i, name: Self.projectName(in: name) ?? name, key: id, kind: .cloud, path: nil)
        }
    }
    func composerTools() -> Int? {
        let labels = ["add files and more", "add photos and files", "add attachments and more", "open tools menu",
                      "add files, images, and more", "add files and tools", "dosya ve daha fazlasini ekle", "fotograf ve dosya ekle",
                      "dosyalari ve daha fazlasini ekle", "araclar menusunu ac", "eklenti ekle"]
        let choices = nodes.indices.filter { i in nodes[i].isControl && nodes[i].enabled && !navigationAncestor(i) &&
            nodes[i].labels.contains { labels.contains(Self.controlName($0)) } }
        return choices.count == 1 ? choices[0] : nil
    }
    func projectMenu() -> ProjectMenu? {
        let search = nodes.indices.filter(searchControl)
        let labels = nodes.indices.filter { i in
            ["AXHeading", "AXStaticText", "AXMenu", "AXList", "AXGroup", "AXPopover", "AXSheet"].contains(nodes[i].role) &&
                nodeText(i).contains { Self.triggers.contains(Self.controlName($0)) || ["no project", "proje yok"].contains(Self.controlName($0)) }
        }
        for marker in search + labels {
            let path = ancestors(marker)
            let semantic = path.first { j in
                let n = nodes[j]
                return ["AXMenu", "AXPopover", "AXSheet", "AXDialog", "AXListBox"].contains(n.role) ||
                    ["AXDialog", "AXApplicationDialog"].contains(n.subrole) || ["dialog", "menu", "listbox"].contains(n.htmlRole)
            }
            // Some Electron popovers expose only a group containing the search field and list.
            let regions = semantic.map { [$0] } ?? (search.contains(marker) ? path.filter { nodes[$0].role == "AXGroup" || nodes[$0].role == "AXList" } : [])
            for region in regions {
                let inside = nodes.indices.filter { ancestors($0).contains(region) }
                guard !inside.contains(where: { nodes[$0].isField && !searchControl($0) }) else { continue }
                let empty = inside.contains { i in
                    nodeText(i).contains { label in
                        let s = Self.controlName(label)
                        return Self.emptyProjects.contains(s) || (s == "proje yok" && nodes[i].role == "AXStaticText"
                            && !ancestors(i).contains { nodes[$0].isControl || nodes[$0].role == "AXMenuItem" || nodes[$0].htmlRole == "option" })
                    }
                }
                let loading = inside.contains { i in nodeText(i).contains { ["loading projects", "projeler yukleniyor"].contains(Self.controlName($0)) } }
                let more = inside.first { i in nodes[i].enabled && nodes[i].isControl && nodes[i].labels.contains { Self.moreProjects.contains(Self.controlName($0)) } }
                let options = inside.compactMap { i in projectOption(i, region: region, inside: inside) }
                guard !options.isEmpty || empty || loading || (semantic != nil && !search.isEmpty) else { continue }
                return ProjectMenu(region: region, options: options, search: inside.first(where: searchControl), more: more,
                                   scrollbar: inside.first { i in nodes[i].role == "AXScrollBar" && nodes[i].enabled },
                                   empty: empty, loading: loading)
            }
        }
        return nil
    }

    private func projectOption(_ i: Int, region: Int, inside: [Int]) -> ProjectOption? {
        let n = nodes[i]
        let semantic = ["AXMenuItem", "AXRow", "AXListBoxOption", "AXLink", "AXRadioButton"].contains(n.role)
            || ["option", "menuitem", "menuitemradio", "treeitem"].contains(n.htmlRole)
        guard i != region, n.enabled, semantic || n.role == "AXButton" else { return nil }
        let path = ancestors(i).dropFirst().prefix(while: { $0 != region })
        if path.contains(where: { ["AXMenuItem", "AXRow", "AXListBoxOption", "AXLink", "AXButton"].contains(nodes[$0].role) }) { return nil }
        let descendants = inside.filter { $0 != i && ancestors($0).contains(i) }
        let snippets = descendants.filter { nodes[$0].role == "AXStaticText" }.compactMap { j in
            (nodes[j].textValue.isEmpty ? nodes[j].labels.first : nodes[j].textValue)?.trimmed
        }
        let strings = (snippets + n.labels).map(\.trimmed).filter { !$0.isEmpty }
        guard let title = strings.first(where: { !$0.hasPrefix("/") && $0.rangeOfCharacter(from: .alphanumerics) != nil })
                ?? strings.first(where: { !$0.hasPrefix("/") }) else { return nil }
        let root = strings.first { $0.hasPrefix("/") }
        let cloudID = projectKey(n) ?? descendants.lazy.compactMap { projectKey(nodes[$0]) }.first
        if cloudID == nil && root == nil && Self.commands.contains(Self.controlName(title)) { return nil }
        let section = (Array(path) + [region]).lazy
            .filter { ["AXGroup", "AXList", "AXMenu", "AXListBox"].contains(nodes[$0].role) }
            .compactMap { nodes[$0].labels.compactMap(Self.sectionKind).first }.first
        let kind: DesktopProject.Kind? = cloudID != nil ? .cloud : root != nil ? .local : section
        return ProjectOption(node: i, name: title, key: cloudID, kind: kind, path: root)
    }

    private var projectIndicators: [Int] {
        nodes.indices.filter { i in nodes[i].isControl && !navigationAncestor(i) && (nodes[i].labels.contains {
            Self.projectName(in: $0) != nil || ["change project", "projeyi degistir"].contains(Self.controlName($0))
        } || ["project-picker-trigger", "composer-project-selector"].contains(where: nodes[i].identifier.contains)) }
    }
    func confirmsLocalRoot(_ project: DesktopProject) -> Bool {
        guard project.kind == .local, confirmsProject(project) else { return false }
        return projectIndicators.contains { i in
            let n = nodes[i]
            if let link = n.link, link.isFileURL && project.roots.contains(link.path) { return true }
            return (n.labels + [n.textValue]).contains(where: project.roots.contains)
        }
    }
    func confirmsProject(_ project: DesktopProject) -> Bool {
        let indicators = projectIndicators
        let pages = nodes.filter { $0.role == "AXWebArea" }.compactMap { Self.cloudKey($0.link) }
        let activeIDs = Set(indicators.compactMap { projectKey(nodes[$0]) } + pages)
        if project.kind == .local && !activeIDs.isEmpty { return false }
        if !activeIDs.isEmpty && project.kind == .cloud && !project.key.hasPrefix("name:") { return activeIDs == [project.key] }
        let named = Set(indicators.flatMap { i in
            let explicit = nodes[i].labels.compactMap(Self.projectName)
            if !explicit.isEmpty { return explicit }
            return nodes[i].labels.filter { !Self.triggers.contains(Self.controlName($0)) }
        })
        return named == [project.name]
    }
}
