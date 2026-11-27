import SwiftUI
import KuyrukCore

extension KuyrukCore.Group {
    var originTitle: String {
        switch desktop?.kind { case .cloud: "ChatGPT"; case .local: "Yerel Desktop"; case nil: "Kuyruk" }
    }
}

struct ProjectRefreshBar: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if model.permission {
                    Button("ChatGPT’den yenile", systemImage: "arrow.clockwise") { Task { await model.refreshCloudProjects() } }
                        .disabled(model.busy || model.storageProblem != nil)
                } else {
                    Button("ChatGPT projeleri için izin ver", systemImage: "lock.open", action: ChatGPTDesktopDriver.requestPermission)
                        .help("Kuyruk’a Erişilebilirlik izni verdikten sonra ChatGPT’den yenile düğmesini kullan.")
                }
                if model.syncingCloud { ProgressView().controlSize(.small) }
                Spacer(minLength: 3)
                Button("Yerel listeyi yenile", systemImage: "arrow.triangle.2.circlepath") { Task { await model.refreshLocalProjects() } }
            }
            if !model.cloudProjectStatus.isEmpty { Text(model.cloudProjectStatus).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            if !model.localProjectStatus.isEmpty { Text(model.localProjectStatus).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct ProjectBrowser: View {
    let model: AppModel
    let mode: Destination
    @Binding var selection: UUID?
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Proje seç").font(.title2.bold())
                Spacer()
                Label(mode.name, systemImage: mode.icon).foregroundStyle(mode.tint)
            }
            TextField("Proje adı veya klasör ara", text: $search).textFieldStyle(.roundedBorder)
            ProjectRefreshBar(model: model)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if search.trimmed.isEmpty {
                        Button {
                            selection = nil; dismiss()
                        } label: {
                            HStack { Label("Projesiz", systemImage: "tray"); Spacer(); if selection == nil { Image(systemName: "checkmark") } }
                                .padding(8).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if mode != .codex { section("ChatGPT projeleri", kind: .cloud) }
                    if mode != .chat { section("Bu Mac’teki Desktop projeleri", kind: .local) }
                    section("Kuyruk projeleri", kind: nil)
                }
            }
            HStack { Spacer(); Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 515, height: 505)
            .task(id: model.permission) {
                await model.refreshLocalProjects()
                if mode != .codex && model.permission && model.cloudProjectStatus.isEmpty
                    && !model.state.projects.contains(where: { $0.desktop?.kind == .cloud }) {
                    await model.refreshCloudProjects()
                }
            }
    }
    @ViewBuilder private func section(_ title: String, kind: DesktopProject.Kind?) -> some View {
        let groups = model.state.projects.filter {
            $0.desktop?.kind == kind && (search.trimmed.isEmpty || $0.name.localizedStandardContains(search) ||
                                        $0.desktop?.roots.contains(where: { $0.localizedStandardContains(search) }) == true)
        }
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 7)
        if groups.isEmpty {
            Text(kind == .cloud && search.isEmpty ? "Hesabındaki projeleri almak için ChatGPT’den yenile’yi kullan." : "Proje bulunamadı.")
                .font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
        }
        ForEach(groups) { group in
            Button {
                selection = group.id
                dismiss()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: group.desktop?.pinned == true ? "pin.fill" : kind == .cloud ? "cloud" : "folder")
                        .foregroundStyle(Palette.accent).frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name).lineLimit(1)
                        if let ref = group.desktop {
                            if !ref.available { Text("Proje seçimi doğrulanamıyor").font(.caption).foregroundStyle(.secondary) }
                            else if !ref.roots.isEmpty {
                                Text(ref.roots.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            } else if groups.filter({ $0.name == group.name }).count > 1 && !ref.key.hasPrefix("name:") {
                                Text(ref.key).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    Spacer()
                    if selection == group.id { Image(systemName: "checkmark").foregroundStyle(Palette.accent) }
                }.padding(.vertical, 6).padding(.horizontal, 8).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(group.desktop?.available == false)
        }
    }
}
