import AppKit
import SwiftUI
import KuyrukCore

struct LabBrowser: View {
    let lab: LocalModelLab
    let picking: Bool
    let choose: (LocalTask) -> Void
    @State private var site: LabSite
    @State private var query = ""
    @State private var readyOnly = false
    @State private var showSettings = false
    @Environment(\.dismiss) private var dismiss

    init(lab: LocalModelLab, picking: Bool = false, site: LabSite = .cachyos, choose: @escaping (LocalTask) -> Void) {
        self.lab = lab
        self.picking = picking
        self.choose = choose
        _site = State(initialValue: site)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if picking {
                HStack { Text("Yerel model seç").font(.title2.bold()); Spacer(); Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            Picker("Cihaz", selection: $site) {
                ForEach(LabSite.allCases) { Text("\($0.name) · \($0.disk)").tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                Label(lab.connection(site).host, systemImage: "network").font(.callout.monospaced())
                Spacer()
                if lab.loading.contains(site) { ProgressView().controlSize(.small) }
                Button("Yenile", systemImage: "arrow.clockwise") { Task { await lab.refresh(site) } }.disabled(lab.loading.contains(site))
                Button("Bağlantı ayarları", systemImage: "gearshape") { showSettings = true }
            }
            if let message = lab.messages[site] {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.orange).font(.callout).textSelection(.enabled)
            }
            if let snapshot = lab.snapshots[site] {
                Text("\(snapshot.models.count) model · \(snapshot.models.filter { $0.engine != nil }.count) çalıştırılabilir · Son okuma \(Date(timeIntervalSince1970: snapshot.when).formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                if snapshot.partial { Text("Diskin bir bölümü okunabildi.").font(.caption).foregroundStyle(.orange) }
                HStack {
                    TextField("Model adı veya dosya yolu ara", text: $query).textFieldStyle(.roundedBorder)
                    Toggle("Çalıştırılabilir", isOn: $readyOnly).toggleStyle(.checkbox)
                }
                let rows = snapshot.models.filter { (!readyOnly || $0.engine != nil) &&
                    (query.trimmed.isEmpty || ($0.name + " " + $0.path).localizedStandardContains(query.trimmed)) }
                if rows.isEmpty { empty(snapshot.models.isEmpty ? "Bu diskte model bulunamadı." : "Aramayla eşleşen model yok.") }
                else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in
                                HStack(spacing: 10) {
                                    Image(systemName: row.engine == nil ? "externaldrive" : "cpu")
                                        .foregroundStyle(row.engine == nil ? Color.secondary : Palette.accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(row.name).font(.headline).lineLimit(2)
                                        Text("\(row.format) · \(ByteCountFormatter.string(fromByteCount: row.bytes, countStyle: .file)) · \(row.engine ?? "Diskte")")
                                            .font(.caption).foregroundStyle(.secondary)
                                        Text(row.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                        if row.engine == nil, let reason = row.reason { Text(reason).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    if row.engine != nil {
                                        Button(picking ? "Seç" : "Görev oluştur") {
                                            choose(LocalTask(site: site, model: row.id, name: row.name))
                                            if picking { dismiss() }
                                        }
                                    }
                                }.padding(.vertical, 9)
                                Divider()
                            }
                        }
                    }
                }
            } else {
                empty(lab.loading.contains(site) ? "\(site.disk) okunuyor…" : "\(site.disk) envanteri henüz okunmadı.")
            }
            if !picking {
                Divider()
                DisclosureGroup("ChatGPT Desktop içinden yerel model çağır") {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Eklentiyi kurduktan sonra yerel araçları destekleyen bir Desktop sohbetinde @ ile Kuyruk Yerel Modeller’i seç.")
                        HStack {
                            Button(lab.installing ? "Ekleniyor…" : "Desktop eklentisini kur") { Task { await lab.installConnection(plugin: true) } }.disabled(lab.installing)
                            Menu("MCP ile bağlan") {
                                Button("Codex MCP bağlantısını ekle") { Task { await lab.installConnection(plugin: false) } }.disabled(lab.installing)
                                Button("STDIO komut yolunu kopyala") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(lab.mcpCommand.path, forType: .string) }
                            }
                        }
                        if !lab.installationMessage.isEmpty { Text(lab.installationMessage).textSelection(.enabled) }
                    }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                }
            }
        }
        .padding(picking ? 18 : 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: site) { if lab.snapshots[site] == nil { await lab.refresh(site) } }
        .sheet(isPresented: $showSettings) { LabSettingsEditor(lab: lab, site: site) }
    }
    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LabSettingsEditor: View {
    let lab: LocalModelLab
    let site: LabSite
    @State private var draft: LabSettings
    @State private var ports: String
    @State private var ollamaPort: String
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss
    init(lab: LocalModelLab, site: LabSite) {
        self.lab = lab
        self.site = site
        let value = lab.connection(site)
        _draft = State(initialValue: value)
        _ports = State(initialValue: value.ports.map(String.init).joined(separator: ", "))
        _ollamaPort = State(initialValue: String(value.ollamaPort))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(site.name + " bağlantısı").font(.title2.bold())
            Form {
                TextField("Tailscale / SSH adı", text: $draft.host)
                TextField("Bağlama noktası", text: $draft.mount, prompt: Text("\(site.disk) otomatik bulunur"))
                TextField("Uzak Python", text: $draft.python)
                TextField("llama-server yolu", text: $draft.llamaServer, prompt: Text("Otomatik"))
                TextField("Ollama portu", text: $ollamaPort)
                TextField("OpenAI uyumlu yerel portlar", text: $ports)
            }.textFieldStyle(.roundedBorder)
            Text("Kuyruk, Mac’teki SSH ayarlarını ve daha önce doğrulanmış cihaz anahtarını kullanır. Portlara seçilen cihazın kendi içinden bağlanır.")
                .font(.caption).foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Kaydet") {
                    let parts = ports.split(separator: ",").map { String($0).trimmed }
                    let numbers = parts.compactMap(Int.init)
                    guard numbers.count == parts.count, let port = Int(ollamaPort.trimmed) else { error = "Portları sayı olarak gir."; return }
                    draft.ports = numbers
                    draft.ollamaPort = port
                    do { try lab.save(draft, site: site); dismiss(); Task { await lab.refresh(site) } }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width: 460)
    }
}
