import SwiftUI
import KuyrukCore
import AppKit

struct GroupsView: View {
    let model: AppModel
    let showQueue: (KuyrukCore.Group, GroupKind) -> Void
    @State private var kind = GroupKind.project
    @State private var editing: KuyrukCore.Group?
    @State private var removing: KuyrukCore.Group?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Grup türü", selection: $kind) {
                    Text("Projeler").tag(GroupKind.project)
                    Text("Kategoriler").tag(GroupKind.category)
                }.pickerStyle(.segmented).frame(maxWidth: 245)
                Spacer()
                Button(kind == .project ? "Yeni proje" : "Yeni kategori", systemImage: "plus") { editing = KuyrukCore.Group(name: "") }
            }
            if kind == .project { ProjectRefreshBar(model: model) }
            let groups = model.state.groups(kind)
            if groups.isEmpty {
                ContentUnavailableView(kind == .project ? "Henüz proje yok" : "Henüz kategori yok",
                                       systemImage: kind == .project ? "folder" : "tag",
                                       description: Text(kind == .project ? "Aynı çalışmaya ait görevleri bir projede topla." : "Bir göreve birden fazla kategori ekleyebilirsin."))
            } else {
                ScrollView { LazyVStack(spacing: 8) {
                    ForEach(groups) { group in
                        HStack(spacing: 13) {
                            Image(systemName: kind == .project ? "folder" : "tag").foregroundStyle(Palette.accent)
                            VStack(alignment: .leading, spacing: 3) {
                                Button(group.name) { showQueue(group, kind) }.buttonStyle(.plain).font(.headline)
                                let count = model.state.items.filter { item in item.phase != .sent && (kind == .project ? item.projectID == group.id : item.categoryIDs.contains(group.id)) }.count
                                Text("\(count) sırada").font(.caption).foregroundStyle(.secondary)
                                if let ref = group.desktop {
                                    Text(([group.originTitle] + ref.roots).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                } else if let folder = group.folder { Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                            }
                            Spacer()
                            if group.desktop == nil {
                                Button("Düzenle") { editing = group }
                                Button { removing = group } label: { Image(systemName: "trash") }.accessibilityLabel("Grubu sil")
                            } else {
                                Button("Görevleri göster") { showQueue(group, kind) }
                            }
                        }.padding(13).background(Palette.paper, in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line))
                    }
                } }
            }
            Spacer(minLength: 0)
        }.padding(23).task { await model.refreshLocalProjects() }
            .sheet(item: $editing) { group in GroupEditor(model: model, kind: kind, group: group) { _ in } }
            .alert("Grup silinsin mi?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { group in
                Button("Vazgeç", role: .cancel) {}
                Button("Sil", role: .destructive) { model.change { $0.removeGroup(group.id, kind: kind) } }
            } message: { group in Text("“\(group.name)” bağlantısı görevlerden kaldırılır. Görevlerin kuyrukta ve geçmişte saklanır.") }
    }
}

struct GroupEditor: View {
    let model: AppModel
    let kind: GroupKind
    let saved: (KuyrukCore.Group) -> Void
    @State private var draft: KuyrukCore.Group
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss
    init(model: AppModel, kind: GroupKind, group: KuyrukCore.Group, saved: @escaping (KuyrukCore.Group) -> Void) {
        self.model = model
        self.kind = kind
        self.saved = saved
        _draft = State(initialValue: group)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(kind == .project ? "Proje" : "Kategori").font(.title2.bold())
            TextField(kind == .project ? "Proje adı" : "Kategori adı", text: $draft.name).textFieldStyle(.roundedBorder)
            if kind == .project {
                Text("Codex çalışma klasörü (isteğe bağlı)").font(.headline)
                HStack {
                    Text(draft.folder ?? "Klasör seçilmedi").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Seç…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK { draft.folder = panel.url?.standardizedFileURL.path }
                    }
                    if draft.folder != nil { Button("Kaldır") { draft.folder = nil } }
                }
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Kaydet") {
                    if model.change({ try $0.saveGroup(draft, kind: kind) }) { saved(draft); dismiss() }
                    else { error = model.feedback ?? "Kaydedilemedi."; model.feedback = nil }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(draft.name.trimmed.isEmpty)
            }
        }.padding(22).frame(width: 390)
    }
}
