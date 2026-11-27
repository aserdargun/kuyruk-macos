import AppKit
import ApplicationServices
import KuyrukCore

enum AXRead {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }
    static func element(_ root: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let v = value(root, attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
}

struct AXNode {
    let element: AXUIElement
    let parent: Int?
    let role, subrole, htmlRole, identifier, textValue, placeholder: String
    let labels: [String]
    let classes: String
    let selected, enabled: Bool
    var link: URL? = nil
    var isControl: Bool { ["AXButton", "AXRadioButton", "AXTab", "AXPopUpButton", "AXCheckBox", "AXMenuButton"].contains(role) }
    var isField: Bool { role == "AXTextArea" || role == "AXTextField" || htmlRole == "textbox" }
    var isAlert: Bool {
        ["alert", "status", "alertdialog"].contains(htmlRole)
            || ["AXApplicationAlert", "AXApplicationStatus", "AXUserInterfaceTooltip"].contains(subrole)
            || ["rate-limit-banner", "usage-limit-banner", "rate-limit-error", "quota-exceeded"].contains(where: identifier.contains)
    }
}

struct AXTree {
    let window: AXUIElement
    var nodes: [AXNode] = []
    var truncated = false
    private static let fields = ["AXRole", "AXSubrole", "AXDOMIdentifier", "AXIdentifier", "AXTitle", "AXDescription", "AXHelp",
                                 "AXValue", "AXPlaceholderValue", "AXSelected", "AXEnabled", "AXARIAAtomic", "AXDOMClassList",
                                 "AXARIACurrent", "AXChildren", "AXDOMRole", "AXRoleDescription", "AXARIAPressed", "AXARIALive", "AXURL"]
    init(window: AXUIElement) { self.window = window }
    init?(_ app: AXUIElement) {
        guard let window = AXRead.element(app, kAXFocusedWindowAttribute) ?? AXRead.element(app, kAXMainWindowAttribute) else { return nil }
        self.init(window: window)
        var queue: [(AXUIElement, Int?)] = [(window, nil)]
        var seen = Set<AXUIElement>()
        var pointer = 0
        while pointer < queue.count && nodes.count < 2500 {
            let (element, parent) = queue[pointer]
            pointer += 1
            guard seen.insert(element).inserted else { continue }
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.fields as CFArray, [], &raw) == .success,
                  let values = raw as? [Any], values.count == Self.fields.count else { continue }
            func str(_ n: Int) -> String { values[n] as? String ?? "" }
            let role = str(0)
            let labels = [str(4), str(5), str(6)].filter { !$0.isEmpty }
            let value = str(7)
            let selected = (values[9] as? Bool == true) || (values[17] as? Bool == true)
                || (["AXRadioButton", "AXCheckBox", "AXTab", "AXButton"].contains(role) && values[7] as? Int == 1)
                || ["true", "page"].contains(str(13))
            let enabled = (values[10] as? Bool) ?? true
            var htmlRole = str(15).lowercased()
            if htmlRole.isEmpty && ["alert", "status"].contains(str(16).lowercased()) { htmlRole = str(16).lowercased() }
            if htmlRole.isEmpty && str(18) == "assertive" { htmlRole = "alert" }
            let node = AXNode(element: element, parent: parent, role: role, subrole: str(1), htmlRole: htmlRole,
                              identifier: [str(2), str(3)].joined(separator: " ").folded, textValue: value,
                              placeholder: str(8), labels: labels, classes: (values[12] as? [String] ?? []).joined(separator: " ").folded,
                              selected: selected, enabled: enabled, link: (values[19] as? URL) ?? URL(string: str(19)).flatMap { $0.scheme != nil ? $0 : nil })
            let index = nodes.count
            nodes.append(node)
            if let children = values[14] as? [AXUIElement] { queue.append(contentsOf: children.map { ($0, index) }) }
        }
        truncated = pointer < queue.count
    }
    func ancestors(_ index: Int) -> [Int] {
        var path = [index]
        while let parent = nodes[path.last!].parent { path.append(parent) }
        return path
    }
    var hasDialog: Bool {
        nodes.contains { ["AXSheet", "AXDialog"].contains($0.role) || ["AXDialog", "AXSystemDialog", "AXApplicationDialog"].contains($0.subrole) || $0.htmlRole == "dialog" }
    }
    func mode() -> Destination? {
        var evidence = Set<Destination>()
        for node in nodes where node.isControl {
            for label in node.labels {
                if let mode = DesktopEvidence.currentMode(label: label) { evidence.insert(mode) }
                if node.selected, let mode = DesktopEvidence.namedMode(label) { evidence.insert(mode) }
            }
        }
        if evidence.count == 1 { return evidence.first }
        return nil
    }
    // Only a paired Chat / Work selector in the same group qualifies for explicit selection.
    func modeChoice(_ wanted: Destination) -> AXNode? {
        guard wanted != .codex else { return nil }
        let choices = nodes.filter { $0.isControl && $0.enabled && $0.labels.contains { DesktopEvidence.namedMode($0) == wanted } }
        let opposite: Destination = wanted == .work ? .chat : .work
        let pairs = choices.filter { choice in
            guard let parent = choice.parent else { return false }
            return nodes.contains { $0.parent == parent && $0.isControl && $0.labels.contains { DesktopEvidence.namedMode($0) == opposite } }
        }
        return pairs.count == 1 ? pairs.first : nil
    }
    var modeSwitcher: AXNode? {
        nodes.first { n in n.isControl && n.enabled && n.labels.contains { DesktopEvidence.currentModeName(label: $0) != nil } }
    }
    // Some builds expose Chat as "ChatGPT" in a three-way menu. The Work and Codex
    // siblings disambiguate this from a two-way ChatGPT / Codex workspace switch.
    func globalMenuChoice(_ want: Destination) -> AXNode? {
        for parent in nodes.indices where nodes[parent].role == "AXMenu" || nodes[parent].htmlRole == "menu" {
            let options = nodes.indices.filter { i in
                let n = nodes[i]
                return (n.isControl || n.role == "AXMenuItem") && n.enabled && ancestors(i).dropFirst().contains(parent)
            }
            var choices: [Destination: [Int]] = [:]
            for i in options {
                let modes = Set(nodes[i].labels.compactMap {
                    $0.folded.trimmed == "chatgpt" ? Destination.chat : DesktopEvidence.namedMode($0)
                })
                if modes.count == 1, let mode = modes.first { choices[mode, default: []].append(i) }
            }
            if Destination.allCases.allSatisfy({ choices[$0]?.count == 1 }), let i = choices[want]?.first { return nodes[i] }
        }
        return nil
    }
    func composer(in app: AXUIElement) -> Int? {
        let focus = AXRead.element(app, kAXFocusedUIElementAttribute)
        let candidates = nodes.indices.filter { index in
            let n = nodes[index]
            guard n.isField && n.enabled else { return false }
            let desc = ([n.placeholder] + n.labels).joined(separator: " ").folded
            return n.classes.contains("prosemirror") || n.identifier.contains("prompt-textarea") ||
                   n.identifier.contains("composer") || ["ask anything", "ask codex", "ask chatgpt", "message chatgpt", "ask a follow",
                       "her seyi sor", "bir sey sor", "mesaj yaz", "describe a task", "message composer", "mesaj yazma alani"].contains(where: desc.contains)
        }
        if let focus, let i = candidates.first(where: { CFEqual(nodes[$0].element, focus) }) { return i }
        if candidates.count == 1 { return candidates[0] }
        // Some Electron versions expose an unlabeled contenteditable as the focused text area.
        if candidates.isEmpty, let focus, let i = nodes.firstIndex(where: { CFEqual($0.element, focus) && $0.role == "AXTextArea" && $0.enabled }),
           ancestors(i).contains(where: { nodes[$0].role == "AXWebArea" }) { return i }
        return nil
    }
    func sendButton(near editor: Int) -> AXNode? {
        let candidates = nodes.indices.filter { nodes[$0].role == "AXButton" && nodes[$0].enabled && nodes[$0].labels.contains(where: DesktopEvidence.isSendButton) }
        let lineage = ancestors(editor)
        for parent in lineage.dropFirst() {
            if ["AXWebArea", "AXWindow"].contains(nodes[parent].role) { break }
            let adjacent = candidates.filter { ancestors($0).contains(parent) }
            if adjacent.count == 1 { return nodes[adjacent[0]] }
            if adjacent.count > 1 { return nil }
        }
        // Chromium can flatten the composer into a web area's immediate children.
        if candidates.count == 1, let only = candidates.first,
           let area = lineage.first(where: { nodes[$0].role == "AXWebArea" }),
           ancestors(only).contains(area), !hasDialog, !hasEarlierMessages { return nodes[only] }
        return nil
    }
    var isGenerating: Bool {
        let names = ["stop", "stop generating", "stop streaming", "stop response", "stop turn", "stop task",
                     "durdur", "yaniti durdur", "uretimi durdur", "gorevi durdur"]
        return nodes.contains { $0.role == "AXButton" && $0.labels.contains { names.contains($0.folded.trimmed) } }
    }
    var hasEarlierMessages: Bool {
        let names = ["copy message", "edit message", "copy response", "read aloud", "mesaji kopyala", "mesaji duzenle", "yaniti kopyala", "sesli oku"]
        return nodes.contains { node in node.role == "AXButton" && node.labels.contains { names.contains($0.folded.trimmed) } }
    }
    func echoed(_ prompt: String, editor: Int?) -> Bool {
        let expected = DesktopEvidence.normalizedText(prompt)
        return nodes.indices.contains { i in
            guard nodes[i].role == "AXStaticText" || nodes[i].role == "AXHeading" else { return false }
            let path = ancestors(i)
            guard !path.contains(where: { nodes[$0].isField || nodes[$0].isControl || nodes[$0].isAlert || nodes[$0].role == "AXLink"
                || nodes[$0].role == "AXToolbar" || nodes[$0].subrole == "AXLandmarkNavigation" }),
                  editor.map({ !path.contains($0) }) ?? true else { return false }
            return ([nodes[i].textValue] + nodes[i].labels).contains { DesktopEvidence.normalizedText($0) == expected }
        }
    }
    func limit(now: Date = .now) -> Hold? {
        for i in nodes.indices where nodes[i].isAlert {
            var parts = nodes[i].labels + [nodes[i].textValue]
            for j in nodes.indices where nodes[j].role == "AXStaticText" && ancestors(j).contains(i) {
                parts.append(nodes[j].textValue.isEmpty ? (nodes[j].labels.first ?? "") : nodes[j].textValue)
            }
            var seen = Set<String>()
            if let hold = Limits.desktopAlert(parts.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: " "), now: now) { return hold }
        }
        return nil
    }
}
