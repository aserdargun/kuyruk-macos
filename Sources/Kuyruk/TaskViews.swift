import SwiftUI
import KuyrukCore

struct QueueRow: View {
    let model: AppModel
    let item: QueueItem
    let rank: Int?
    let edit, inspect, remove: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let rank {
                Text("\(rank)").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary).frame(minWidth: 21).padding(.top, 2)
            } else { Image(systemName: "checkmark.circle").foregroundStyle(Palette.accent).padding(.top, 2) }
            VStack(alignment: .leading, spacing: 6) {
                Button(action: inspect) { Text(item.displayTitle).font(.headline).multilineTextAlignment(.leading).lineLimit(2) }.buttonStyle(.plain)
                if !item.title.trimmed.isEmpty {
                    Text(item.prompt).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { metadata }
                    ScrollView(.horizontal) { HStack(spacing: 10) { metadata } }.scrollIndicators(.hidden)
                }
                if let note = item.note {
                    Label(note, systemImage: "exclamationmark.circle").foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if item.phase == .review {
                    HStack {
                        Button("Gönderilmiş olarak işaretle") { model.review(item, sent: true) }
                        Button("Kontrol ettim, sıraya al") { model.review(item, sent: false) }
                    }.controlSize(.small)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Görevi görüntüle", action: inspect)
                if item.phase == .queued {
                    Button("Düzenle", action: edit)
                    Divider()
                    Button("Bir sıra yukarı") { model.change { $0.move(item.id, offset: -1) } }
                        .disabled(model.state.neighbor(of: item.id, offset: -1) == nil)
                    Button("Bir sıra aşağı") { model.change { $0.move(item.id, offset: 1) } }
                        .disabled(model.state.neighbor(of: item.id, offset: 1) == nil)
                }
                if [.queued, .sent, .review].contains(item.phase) {
                    Divider()
                    Button("Görevi sil", role: .destructive, action: remove)
                }
            } label: { Image(systemName: "ellipsis").frame(width: 22, height: 20) }
                .menuStyle(.borderlessButton).fixedSize().menuIndicator(.hidden).accessibilityLabel("Görev işlemleri")
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line, lineWidth: 1))
    }
    @ViewBuilder private var metadata: some View {
        Label(item.local.map { "\($0.site.name) · \($0.name)" } ?? item.destination.name, systemImage: item.local == nil ? item.destination.icon : "cpu").font(.caption.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 3).foregroundStyle(item.destination.tint)
            .background(item.destination.tint.opacity(0.10), in: Capsule())
        if let name = model.state.projects.first(where: { $0.id == item.projectID })?.name {
            Label(name, systemImage: "folder").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(model.state.categories.filter { item.categoryIDs.contains($0.id) }) { group in
            Label(group.name, systemImage: "tag").font(.caption).foregroundStyle(.secondary)
        }
        if let sent = item.sentAt {
            Text(sent.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ItemEditor: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: QueueItem
    @State private var creating: GroupKind?
    @State private var choosingProject = false
    @State private var choosingModel = false
    @State private var validation = ""
    @FocusState private var promptFocused: Bool
    private let isNew: Bool

    init(model: AppModel, item: QueueItem) {
        self.model = model
        isNew = !model.state.items.contains { $0.id == item.id }
        _draft = State(initialValue: item)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(isNew ? "Yeni görev" : "Görevi düzenle").font(.title2.bold())
            HStack {
                Text("Çalıştırıcı")
                Button(draft.local.map { "\($0.site.name) · \($0.name)" } ?? "Yerel model seç…") { choosingModel = true }.lineLimit(1)
                if draft.local != nil { Button("ChatGPT’ye dön") { draft.local = nil } }
                else { Text("ChatGPT Desktop").font(.caption).foregroundStyle(.secondary) }
            }
            if draft.local != nil {
                Toggle("Görevi ve yerel yanıtı ChatGPT projesine aktar", isOn: Binding(get: { draft.local?.share == true }, set: { draft.local?.share = $0 }))
                if draft.local?.share == false { Text("Yanıtı Kuyruk’ta görev ayrıntılarında göreceksin.").font(.caption).foregroundStyle(.secondary) }
            }
            if draft.local == nil || draft.local?.share == true {
            Picker("Hedef", selection: $draft.destination) {
                ForEach(Destination.allCases) { Label($0.name, systemImage: $0.icon).tag($0) }
            }.pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Görev metni").font(.headline)
                TextEditor(text: $draft.prompt).font(.body).focused($promptFocused)
                    .scrollContentBackground(.hidden).padding(6).frame(minHeight: 102, idealHeight: 140)
                    .background(Palette.paper, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.line))
                    .accessibilityLabel("Görev metni")
            }
            TextField("Kısa başlık (isteğe bağlı)", text: $draft.title).textFieldStyle(.roundedBorder)
            HStack {
                Text("Proje")
                let selected = model.state.projects.first { $0.id == draft.projectID }
                Button {
                    choosingProject = true
                } label: {
                    HStack {
                        Text(selected.map { "\($0.name) · \($0.originTitle)" } ?? "Proje seç…").lineLimit(1)
                        Spacer(); Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }.accessibilityLabel("Proje seç")
                Button("Yeni Kuyruk projesi", systemImage: "plus") { creating = .project }
            }
            if draft.local?.share != false, let ref = model.state.projects.first(where: { $0.id == draft.projectID })?.desktop, !ref.supports(draft.destination) || !ref.available {
                Text("Bu hedef için başka bir proje seç veya modu değiştir.").foregroundStyle(.orange).font(.caption)
            }
            HStack {
                Text("Kategoriler")
                Menu {
                    if model.state.categories.isEmpty { Text("Henüz kategori yok") }
                    ForEach(model.state.categories) { group in
                        Toggle(group.name, isOn: Binding(get: { draft.categoryIDs.contains(group.id) }, set: { on in
                            if on { draft.categoryIDs.insert(group.id) } else { draft.categoryIDs.remove(group.id) }
                        }))
                    }
                } label: {
                    let names = model.state.categories.filter { draft.categoryIDs.contains($0.id) }.map(\.name)
                    Text(names.isEmpty ? "Kategori seç" : names.joined(separator: ", ")).lineLimit(1)
                }
                Button("Yeni kategori", systemImage: "plus") { creating = .category }
            }
            if !validation.isEmpty { Text(validation).foregroundStyle(.red).font(.caption) }
            Divider()
            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Kuyruğa ekle" : "Kaydet") {
                    if model.change({ try $0.put(draft) }) { dismiss() }
                    else { validation = model.feedback ?? "Kaydedilemedi."; model.feedback = nil }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.prompt.trimmed.isEmpty || model.storageProblem != nil ||
                              (draft.projectID != nil && (try? model.state.checkedProject(for: draft)) == nil))
            }
        }.padding(23).frame(width: 552).frame(minHeight: 410)
            .onAppear { promptFocused = true }
            .sheet(isPresented: $choosingProject) { ProjectBrowser(model: model, mode: draft.local?.share == false ? .work : draft.destination, selection: $draft.projectID) }
            .sheet(isPresented: $choosingModel) {
                LabBrowser(lab: model.lab, picking: true, site: draft.local?.site ?? .cachyos) { local in
                    var selected = local
                    selected.share = draft.local?.share ?? false
                    draft.local = selected
                }.frame(width: 610, height: 510)
            }
            .sheet(item: $creating) { kind in
                GroupEditor(model: model, kind: kind, group: KuyrukCore.Group(name: "")) { group in
                    if kind == .project { draft.projectID = group.id } else { draft.categoryIDs.insert(group.id) }
                }
            }
    }
}

struct ItemDetail: View {
    let item: QueueItem
    let state: QueueData
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(item.displayTitle).font(.title2.bold()).textSelection(.enabled)
            if let local = item.local {
                Label("\(local.site.name) · \(local.name)", systemImage: "cpu")
                if local.share { Label("Aktarım · " + item.destination.name, systemImage: item.destination.icon) }
            } else { Label(item.destination.name, systemImage: item.destination.icon).foregroundStyle(item.destination.tint) }
            if let group = state.projects.first(where: { $0.id == item.projectID }) { Label(group.name, systemImage: "folder") }
            let categories = state.categories.filter { item.categoryIDs.contains($0.id) }
            if !categories.isEmpty { Label(categories.map(\.name).joined(separator: ", "), systemImage: "tag") }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.prompt)
                    if let reply = item.localReply {
                        Divider()
                        Text("Yerel model yanıtı · " + reply.engine).font(.headline)
                        Text(reply.answer)
                    }
                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(22).frame(width: 540, height: 375)
    }
}
