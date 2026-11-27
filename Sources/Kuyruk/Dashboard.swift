import SwiftUI
import KuyrukCore

enum Page: Hashable {
    case queue(Destination?), history, groups, settings, lab
    var title: String {
        switch self {
        case .queue(let mode): mode?.name ?? "Görev kuyruğu"
        case .history: "Görev geçmişi"
        case .lab: "Yerel modeller"
        case .groups: "Projeler ve kategoriler"
        case .settings: "Limitler ve bağlantı"
        }
    }
    var mode: Destination? { if case .queue(let mode) = self { return mode }; return nil }
}

struct Dashboard: View {
    @Bindable var model: AppModel
    @Environment(AppUpdates.self) private var updates
    @Environment(\.openWindow) private var openWindow
    @State private var page: Page = .queue(nil)
    @State private var project: UUID?
    @State private var category: UUID?
    @State private var search = ""
    @State private var editing: QueueItem?
    @State private var deleting: QueueItem?
    @State private var detail: QueueItem?
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model, page: $page).frame(width: 214)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    Text(page.title).font(.system(size: 28, weight: .semibold, design: .rounded)).tracking(-0.7)
                    Spacer()
                    Button { add() } label: { Label("Yeni görev", systemImage: "plus").fontWeight(.medium) }
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.storageProblem != nil)
                }.padding(.horizontal, 25).padding(.vertical, 19)
                Divider()
                if let release = updates.availableVersion {
                    HStack {
                        Label("Kuyruk \(release) indirildi.", systemImage: "arrow.down.circle")
                        Spacer()
                        Button("Güncellemeyi aç…") { openWindow(id: "updates") }
                    }.padding(.horizontal, 24).padding(.vertical, 8)
                }
                if let issue = model.storageProblem {
                    Label(issue, systemImage: "exclamationmark.triangle").padding(18).foregroundStyle(.red)
                }
                switch page {
                case .queue, .history:
                    queueContent
                case .groups:
                    GroupsView(model: model) { group, kind in
                        project = kind == .project ? group.id : nil
                        category = kind == .category ? group.id : nil
                        search = ""
                        page = .queue(nil)
                    }
                case .settings: ConnectionView(model: model)
                case .lab:
                    LabBrowser(lab: model.lab) { local in
                        var item = QueueItem()
                        item.local = local
                        editing = item
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 880, minHeight: 550)
        .onChange(of: model.newItemRequest) { _, _ in add() }
        .onChange(of: model.state.projects.map(\.id)) { _, ids in if let project, !ids.contains(project) { self.project = nil } }
        .onChange(of: model.state.categories.map(\.id)) { _, ids in if let category, !ids.contains(category) { self.category = nil } }
        .sheet(item: $editing) { item in ItemEditor(model: model, item: item) }
        .sheet(item: $detail) { item in ItemDetail(item: model.state.items.first { $0.id == item.id } ?? item, state: model.state) }
        .alert("Görev silinsin mi?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button("Vazgeç", role: .cancel) {}
            Button("Sil", role: .destructive) { model.change { $0.remove(item.id) } }
        } message: { item in Text(item.displayTitle) }
        .alert("Kuyruk", isPresented: Binding(get: { model.feedback != nil }, set: { if !$0 { model.feedback = nil } })) {
            Button("Tamam") { model.feedback = nil }
        } message: { Text(model.feedback ?? "") }
    }
    private func add() {
        editing = QueueItem(destination: page.mode ?? .work, projectID: project, categoryIDs: Set([category].compactMap { $0 }))
    }
    @ViewBuilder private var queueContent: some View {
        let isHistory = page == .history
        let displayed = model.state.visible(history: isHistory, destination: page.mode, project: project, category: category, search: search)
        if !isHistory { RunnerBar(model: model, openSettings: { page = .settings }) }
        HStack(spacing: 10) {
            GroupFilter(label: "Proje", icon: "folder", options: model.state.projects, selection: $project)
            GroupFilter(label: "Kategori", icon: "tag", options: model.state.categories, selection: $category)
            Spacer(minLength: 4)
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Görev ara", text: $search).textFieldStyle(.plain).frame(minWidth: 65, idealWidth: 125, maxWidth: 170)
            if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel("Aramayı temizle") }
        }.padding(.horizontal, 25).padding(.vertical, 14)
        Divider()
        if displayed.isEmpty {
            let filtered = project != nil || category != nil || !search.isEmpty || page.mode != nil
            VStack(spacing: 13) {
                Image(systemName: isHistory ? "paperplane" : "tray.2").font(.system(size: 32, weight: .light))
                    .foregroundStyle(Palette.accent).frame(width: 72, height: 72)
                    .background(Palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 19))
                Text(filtered ? "Eşleşen görev yok" : isHistory ? "Henüz gönderim yok" : "Kuyruğun boş")
                    .font(.title2.weight(.semibold))
                Text(filtered ? "Filtreleri değiştirebilir veya yeni bir görev ekleyebilirsin." :
                     isHistory ? "Gönderilen görevler ve yerel model yanıtları burada görünür." : "Bir görev yaz ve hangi modelde çalışacağını seç.")
                    .foregroundStyle(.secondary)
                if !isHistory { Button("Görev ekle") { add() }.controlSize(.large) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let ranks = Dictionary(uniqueKeysWithValues: model.state.items.filter { $0.phase != .sent }.enumerated().map { ($0.element.id, $0.offset + 1) })
            ScrollView { LazyVStack(spacing: 9) {
                ForEach(displayed) { item in
                    QueueRow(model: model, item: item, rank: ranks[item.id], edit: { editing = item }, inspect: { detail = item }, remove: { deleting = item })
                }
            }.padding(.horizontal, 22).padding(.vertical, 15) }
        }
        HStack {
            Text("\(displayed.count) görev")
            Spacer()
            if !isHistory { Text("Gönderim sırası tüm projeler için ortaktır.") }
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 25).padding(.vertical, 10)
    }
}

private struct Sidebar: View {
    let model: AppModel
    @Binding var page: Page
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(nsImage: KuyrukMark.tail).resizable().scaledToFit()
                    .frame(width: 38, height: 38).accessibilityHidden(true)
                Text("Kuyruk").font(.system(size: 27, weight: .bold, design: .rounded))
            }.padding(.bottom, 26).padding(.leading, 8)
            row(.queue(nil), "tray.full", count: model.state.items.filter { $0.phase != .sent }.count)
            row(.history, "paperplane")
            Text("Hedefler").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.60)).padding(.top, 23).padding(.leading, 11).padding(.bottom, 5)
            ForEach(Destination.allCases) { mode in row(.queue(mode), mode.icon) }
            row(.lab, "cpu")
            Spacer()
            row(.groups, "folder.badge.gearshape")
            row(.settings, "slider.horizontal.3")
            Rectangle().fill(.white.opacity(0.16)).frame(height: 1).padding(.vertical, 11)
            HStack(spacing: 8) {
                Circle().fill(model.state.automatic ? Palette.mint : Color.white.opacity(0.4)).frame(width: 7, height: 7)
                Text(model.state.automatic ? "Otomatik gönderim açık" : "Otomatik gönderim kapalı").font(.caption)
            }.padding(.leading, 10).foregroundStyle(.white.opacity(0.8))
        }.padding(.horizontal, 13).padding(.top, 25).padding(.bottom, 17)
        .frame(maxHeight: .infinity).foregroundStyle(.white).background(Palette.ink)
    }
    private func row(_ dest: Page, _ icon: String, count: Int? = nil) -> some View {
        Button { page = dest } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 20)
                Text(dest.title).lineLimit(1)
                Spacer(minLength: 0)
                if let count { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8)) }
            }.font(.system(size: 13, weight: page == dest ? .semibold : .regular)).padding(.horizontal, 10).frame(height: 34)
                .background(.white.opacity(page == dest ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(page == dest ? [.isSelected] : [])
    }
}

private struct GroupFilter: View {
    let label: String
    let icon: String
    let options: [KuyrukCore.Group]
    @Binding var selection: UUID?
    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                Text("Tümü").tag(nil as UUID?)
                ForEach(options) { option in Text(option.desktop == nil ? option.name : "\(option.name) · \(option.originTitle)").tag(Optional(option.id)) }
            }.pickerStyle(.inline)
        } label: {
            Label(options.first { $0.id == selection }?.name ?? label, systemImage: icon).lineLimit(1)
        }.fixedSize().accessibilityLabel("\(label) filtresi")
    }
}

private struct RunnerBar: View {
    let model: AppModel
    let openSettings: () -> Void
    var body: some View {
        let head = model.state.head
        let hold = head.flatMap { $0.needsDesktop ? model.state.holds[$0.destination] : nil }.flatMap { $0.applies(at: .now) ? $0 : nil }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: model.busy ? "arrow.triangle.2.circlepath" : hold != nil ? "clock" : "list.bullet")
                    .foregroundStyle(Palette.accent)
                Text(model.busy ? model.activity : hold != nil ? "Limit bekleniyor" : model.state.automatic ? "Kuyruk çalışıyor" : "Kuyruk duraklatıldı")
                    .font(.headline)
                Spacer()
                Button(model.state.automatic ? "Duraklat" : "Başlat", systemImage: model.state.automatic ? "pause.fill" : "play.fill") {
                    model.setAuto(!model.state.automatic)
                }.disabled(model.storageProblem != nil || head?.phase == .review)
                Button(head?.needsDesktop == false ? "Sıradakini çalıştır" : "Sıradakini gönder") { Task { await model.run(manual: true) } }
                    .disabled(model.busy || head?.phase != .queued || model.storageProblem != nil)
                    .help("Ana kuyruktaki ilk görevi bir kez gönder")
            }
            if let head {
                Text("Sıradaki · \(head.displayTitle) → \(head.runningTarget)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            if let hold {
                HStack {
                    Text(hold.until.map { "Yeniden başlama \($0.formatted(date: .abbreviated, time: .shortened))" } ?? hold.reason)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Button("Limit ayarları", action: openSettings).buttonStyle(.link)
                }
            }
            if !model.permission && head?.needsDesktop != false {
                Button("Masaüstüne gönderim için Erişilebilirlik izni ver", action: ChatGPTDesktopDriver.requestPermission)
                    .buttonStyle(.link).font(.caption)
            }
        }.padding(15).background(Palette.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 22).padding(.top, 17)
    }
}
