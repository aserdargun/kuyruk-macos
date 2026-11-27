import Foundation

public enum DesktopEvidence {
    public static func normalizedText(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{200b}", with: "")
            .replacingOccurrences(of: "\u{feff}", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    public static func namedMode(_ name: String) -> Destination? {
        switch name.trimmed.folded {
        case "codex", "codex mode", "codex modu": .codex
        case "chat", "sohbet", "chat mode", "sohbet modu", "chatgpt chat", "chatgpt sohbet": .chat
        case "work", "calisma", "work mode", "calisma modu", "chatgpt work", "chatgpt calisma": .work
        default: nil
        }
    }
    public static func currentModeName(label: String) -> String? {
        let label = label.folded
        for marker in ["current mode:", "current mode is ", "current mode, ", "current mode ", "gecerli mod:", "mevcut mod:"] {
            if let range = label.range(of: marker) { return String(label[range.upperBound...]).trimmed }
        }
        return nil
    }
    public static func currentMode(label: String) -> Destination? { currentModeName(label: label).flatMap(namedMode) }
    public static func isSendButton(_ label: String) -> Bool {
        let name = label.folded.trimmed
        let matches = ["send", "send message", "send prompt", "submit prompt", "send to chatgpt",
                       "gonder", "mesaj gonder", "mesaji gonder", "istemi gonder", "promptu gonder"]
        return matches.contains(name) || matches.contains(where: { name.hasPrefix($0 + " (") })
    }
}
