import AppKit
import Observation
import SwiftUI

private struct UpdateReply: Decodable {
    let status: String
    var version: String?
    var build: Int?
    var path: String?
    var message: String?
}

@Observable @MainActor
final class AppUpdates {
    let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    private let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    private let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.aserdargun.Sira/Updates", isDirectory: true)
    private static let preference = "Kuyruk.automaticallyDownloadUpdates"
    private var started = false
    private(set) var automatic: Bool
    private(set) var checking = false
    private(set) var availableVersion: String?
    private(set) var status = "Yeni sürüm denetlenebilir."
    private(set) var checkedAt: Date?

    init() {
        automatic = UserDefaults.standard.object(forKey: Self.preference) as? Bool ?? true
    }

    func start() {
        guard !started else { return }
        started = true
        Task {
            if !checking, let saved = try? await runHelper("cached"), saved.status == "ready" {
                availableVersion = saved.version
                status = "Güncelleme indirildi."
            }
            while !Task.isCancelled {
                if automatic { await check() }
                do { try await Task.sleep(for: .seconds(4 * 60 * 60)) }
                catch { return }
            }
        }
    }

    func setAutomatic(_ enabled: Bool) {
        automatic = enabled
        UserDefaults.standard.set(enabled, forKey: Self.preference)
        if enabled { Task { await check() } }
    }

    func check() async {
        guard !checking else { return }
        checking = true
        status = "GitHub’daki sürüm denetleniyor…"
        defer { checking = false }
        do {
            let reply = try await runHelper("check")
            switch reply.status {
            case "current":
                availableVersion = nil
                checkedAt = .now
                status = "Kuyruk güncel."
            case "ready":
                availableVersion = reply.version
                checkedAt = .now
                status = "Güncelleme indirildi ve doğrulandı."
            default:
                status = reply.message ?? "Güncelleme denetlenemedi."
            }
        } catch { status = error.localizedDescription }
    }

    func openInstaller() async {
        guard !checking, availableVersion != nil else { return }
        checking = true
        defer { checking = false }
        do {
            let reply = try await runHelper("verify")
            guard reply.status == "ready", let file = reply.path, let next = reply.build,
                  next > build, let version = reply.version,
                  version.range(of: #"^[0-9]{1,5}(\.[0-9]{1,5}){1,2}$"#, options: .regularExpression) != nil else {
                availableVersion = nil
                status = reply.message ?? "Güncellemeleri tekrar denetle."
                return
            }
            let expected = cache.appendingPathComponent("Kuyruk-\(version)-\(next).pkg")
            guard URL(fileURLWithPath: file).standardizedFileURL == expected.standardizedFileURL,
                  let installer = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.installer") else {
                status = "macOS Yükleyici açılamadı."
                return
            }
            _ = try await NSWorkspace.shared.open([expected], withApplicationAt: installer, configuration: .init())
            status = "Güncellemeyi macOS Yükleyici’de tamamlayabilirsin."
        } catch { status = error.localizedDescription }
    }

    private func runHelper(_ mode: String) async throws -> UpdateReply {
        guard let script = Bundle.main.url(forResource: "update", withExtension: "py") else {
            throw UpdateProblem("Güncelleme bileşeni bulunamadı.")
        }
        let arguments = ["-B", script.path, mode, cache.path, String(build)]
        return try await Task.detached(priority: .utility) {
            let (status, data) = try LabProcess.run(URL(fileURLWithPath: "/usr/bin/python3"), arguments, timeoutSeconds: 300)
            guard status == 0, let reply = try? JSONDecoder().decode(UpdateReply.self, from: data) else {
                throw UpdateProblem("Güncelleme denetimi tamamlanamadı.")
            }
            return reply
        }.value
    }
}

private struct UpdateProblem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct UpdateControls: View {
    let updates: AppUpdates
    let sending: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Güncellemeler").font(.title3.bold())
                Spacer()
                Text("Kuyruk \(updates.installed)").foregroundStyle(.secondary)
            }
            Toggle("Yeni sürümleri otomatik indir", isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
            Text("Kuyruk açıldığında ve açıkken dört saatte bir özel GitHub deposunu denetler.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if updates.checking { ProgressView().controlSize(.small) }
                Text(updates.status).font(.callout).textSelection(.enabled)
            }
            if let date = updates.checkedAt {
                Text("Son denetim · \(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Şimdi denetle") { Task { await updates.check() } }.disabled(updates.checking)
                if let version = updates.availableVersion {
                    Button("\(version) sürümünü yükle…") { Task { await updates.openInstaller() } }
                        .buttonStyle(.borderedProminent).disabled(updates.checking || sending)
                }
            }
        }
    }
}

struct UpdatesMenuAction: View {
    let updates: AppUpdates
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(updates.availableVersion.map { "Güncelleme hazır · \($0)…" } ?? "Güncellemeleri denetle…") {
            openWindow(id: "updates")
            NSApp.activate()
            Task { await updates.check() }
        }
    }
}
