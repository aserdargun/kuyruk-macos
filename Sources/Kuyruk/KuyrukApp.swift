import SwiftUI
import AppKit
import Darwin
import KuyrukCore

@main
@MainActor
struct KuyrukApp: App {
    @State private var model: AppModel
    @State private var updates = AppUpdates()
    @NSApplicationDelegateAdaptor(Lifetime.self) private var delegate
    init() {
        // A disappearing child pipe (for example a signed-out CLI) is a recoverable write error.
        signal(SIGPIPE, SIG_IGN)
        let data = AppModel()
        _model = State(initialValue: data)
        Task { await data.refreshLocalProjects(); data.monitor() }
    }
    var body: some Scene {
        Window("Kuyruk", id: "backlog") {
            Dashboard(model: model).environment(updates).tint(Palette.accent)
                .task { updates.start() }
        }
        .defaultSize(width: 1060, height: 710)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) { UpdatesMenuAction(updates: updates) }
            CommandGroup(replacing: .newItem) { NewTaskAction(model: model) }
        }
        Window("Kuyruk Güncellemeleri", id: "updates") {
            UpdateControls(updates: updates, sending: model.busy).padding(22).frame(width: 415)
        }
        .windowResizability(.contentSize)
        MenuBarExtra {
            MenuActions(model: model, updates: updates)
        } label: {
            Image(nsImage: KuyrukMark.menu).accessibilityLabel("Kuyruk")
        }
    }
}

class Lifetime: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidFinishLaunching(_ notification: Notification) { NSApp.setActivationPolicy(.regular) }
}
struct NewTaskAction: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Yeni görev") {
            openWindow(id: "backlog")
            NSApp.activate()
            model.newItemRequest += 1
        }.keyboardShortcut("n")
    }
}
private struct MenuActions: View {
    let model: AppModel
    let updates: AppUpdates
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Kuyruk’u aç") { openWindow(id: "backlog"); NSApp.activate() }
        NewTaskAction(model: model)
        Divider()
        if let head = model.state.head { Text("Sıradaki · \(head.displayTitle)") }
        Button(model.state.automatic ? "Kuyruğu duraklat" : "Kuyruğu başlat") { model.setAuto(!model.state.automatic) }
            .disabled(model.storageProblem != nil || model.state.head?.phase == .review)
        Divider()
        UpdatesMenuAction(updates: updates)
        Button("Kuyruk’tan çık") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

enum Palette {
    static let ink = Color(red: 0.10, green: 0.17, blue: 0.18)
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.36, green: 0.80, blue: 0.69, alpha: 1)
            : NSColor(red: 0.03, green: 0.43, blue: 0.36, alpha: 1)
    })
    static let mint = Color(red: 0.65, green: 0.87, blue: 0.77)
    static let paper = Color(nsColor: .controlBackgroundColor)
    static let line = Color.primary.opacity(0.11)
}
extension Destination {
    var icon: String {
        switch self { case .codex: "chevron.left.forwardslash.chevron.right"; case .chat: "bubble.left"; case .work: "briefcase" }
    }
    var tint: Color {
        switch self { case .codex: .indigo; case .chat: Palette.accent; case .work: .orange }
    }
}

enum KuyrukMark {
    @MainActor static let tail = Bundle.main.url(forResource: "KuyrukTail", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) } ?? NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Kuyruk")!

    @MainActor static let menu: NSImage = {
        let original = tail
        let result = NSImage(size: NSSize(width: 19, height: 19), flipped: false) { bounds in
            original.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        result.isTemplate = true
        result.accessibilityDescription = "Kuyruk"
        return result
    }()
}
