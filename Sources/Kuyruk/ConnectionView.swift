import SwiftUI
import ServiceManagement
import KuyrukCore

struct ConnectionView: View {
    @Environment(AppUpdates.self) private var updates
    let model: AppModel
    @State private var clockFor: Destination?
    @State private var testMode = Destination.work
    @State private var loginStatus = SMAppService.mainApp.status
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Yenilenme zamanları").font(.title3.bold())
                    Text("Sıradaki görevin limiti doluysa kuyruk bekler. Otomatik gönderim açıkken süresi gelen görev yeniden denenir.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(Destination.allCases) { mode in
                        let hold = model.state.holds[mode].flatMap { $0.applies(at: .now) ? $0 : nil }
                        HStack(spacing: 11) {
                            Image(systemName: mode.icon).foregroundStyle(mode.tint).frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(mode.name).font(.headline)
                                if let hold {
                                    Text(hold.until.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Yenilenme saati bilinmiyor")
                                        .font(.callout).foregroundStyle(.secondary)
                                    Text(hold.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                } else { Text("Bekleme tanımlı değil").font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if hold != nil { Button("Kaldır") { model.setHold(mode, until: nil) } }
                            Button("Saat belirle") { clockFor = mode }
                        }.padding(.vertical, 5)
                        if mode != Destination.allCases.last { Divider() }
                    }
                }.panel()
                VStack(alignment: .leading, spacing: 12) {
                    Text("ChatGPT Desktop").font(.title3.bold())
                    HStack {
                        Label(model.permission ? "Erişilebilirlik izni açık" : "Erişilebilirlik izni gerekli",
                              systemImage: model.permission ? "checkmark.circle" : "lock").foregroundStyle(Palette.accent)
                        Spacer()
                        if !model.permission { Button("İzin ayarlarını aç", action: ChatGPTDesktopDriver.requestPermission) }
                    }
                    Text("Bağlantı denemesi seçtiğin modda boş sohbet açar ve yazı alanını kontrol eder. Gönderim için Mac’in kilidi açık olmalı.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Picker("Denenecek mod", selection: $testMode) { ForEach(Destination.allCases) { Text($0.name).tag($0) } }
                            .labelsHidden().frame(maxWidth: 195)
                        Button("Bağlantıyı sına") { Task { await model.probe(testMode) } }.disabled(model.busy || !model.permission)
                    }
                    Divider()
                    Toggle("Codex hesabının kotasını gönderimden önce oku", isOn: Binding(get: { model.state.readCodexQuota }, set: model.setAccountCheck))
                    Text("Bu seçenek Codex CLI oturumunu kullanır. CLI ve Desktop’ta aynı hesabı kullan. Chat ve Work için limit uyarısı veya belirlediğin saat geçerlidir.")
                        .font(.caption).foregroundStyle(.secondary)
                }.panel()
                VStack(alignment: .leading, spacing: 9) {
                    Toggle("Oturum açıldığında Kuyruk’u başlat", isOn: Binding(get: { loginStatus == .enabled || loginStatus == .requiresApproval }, set: { on in
                        Task {
                            do {
                                if on { try SMAppService.mainApp.register() }
                                else { try await SMAppService.mainApp.unregister() }
                                loginStatus = SMAppService.mainApp.status
                            } catch { model.feedback = "Oturum açma ayarı güncellenemedi. Kuyruk’u Uygulamalar klasöründen açıp tekrar dene. \(error.localizedDescription)" }
                        }
                    }))
                    if loginStatus == .requiresApproval {
                        Button("Oturum açma öğelerinde izin ver") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    Text("Pencereyi kapattığında kuyruk menü çubuğunda çalışır. Uykuda geçen bir yenilenme saati, Mac uyanıp kilidi açıldığında işlenir.")
                        .font(.caption).foregroundStyle(.secondary)
                }.panel()
                UpdateControls(updates: updates, sending: model.busy).panel()
            }.padding(22)
        }.sheet(item: $clockFor) { mode in ResetEditor(model: model, mode: mode) }
    }
}
private extension View {
    func panel() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }
}
private struct ResetEditor: View {
    let model: AppModel
    let mode: Destination
    @State private var date: Date
    @State private var all = false
    @Environment(\.dismiss) private var dismiss
    init(model: AppModel, mode: Destination) {
        self.model = model
        self.mode = mode
        let current = model.state.holds[mode]?.until
        _date = State(initialValue: current.flatMap { $0 > .now ? $0 : nil } ?? .now.addingTimeInterval(3600))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Limit yenilenmesi").font(.title2.bold())
            Label(mode.name, systemImage: mode.icon).foregroundStyle(mode.tint)
            DatePicker("Tarih ve saat", selection: $date, displayedComponents: [.date, .hourAndMinute])
            Text(TimeZone.current.localizedName(for: .generic, locale: .current) ?? TimeZone.current.identifier)
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Aynı zamanı üç hedefe de uygula", isOn: $all)
            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Kaydet") {
                    model.setHold(mode, until: date, all: all)
                    dismiss()
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(date <= .now)
            }
        }.padding(23).frame(width: 415)
    }
}
