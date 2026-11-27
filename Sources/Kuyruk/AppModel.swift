import AppKit
import Observation
import KuyrukCore

@MainActor
protocol DesktopSending {
    func deliver(_ item: QueueItem, project: KuyrukCore.Group?, check: () throws -> Void, beforePress: () throws -> Void) async throws
    func probe(_ destination: Destination) async throws
    func cloudProjects() async throws -> CloudProjectList
}

@Observable @MainActor
final class AppModel {
    let lab: LocalModelLab
    private(set) var state = QueueData()
    private(set) var busy = false
    private(set) var activity = ""
    private(set) var storageProblem: String?
    var feedback: String?
    var permission = false
    private(set) var localProjectStatus = ""
    private(set) var cloudProjectStatus = ""
    private(set) var syncingCloud = false
    @ObservationIgnored private var syncingLocal = false
    var newItemRequest = 0
    @ObservationIgnored private var file: QueueFile?
    @ObservationIgnored private let desktop: DesktopSending
    @ObservationIgnored private let readQuota: () async -> CodexAllowance
    @ObservationIgnored private let sessionReady: () -> Bool
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var lastUnknownCheck: Date?
    @ObservationIgnored private var nextDispatch = Date.distantPast
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    init(directory: URL? = nil, desktop: DesktopSending? = nil, lab: LocalModelLab? = nil,
         readQuota: @escaping () async -> CodexAllowance = { await CodexAccount.allowance() },
         sessionReady: @escaping () -> Bool = { ChatGPTDesktopDriver.sessionAvailable }) {
        self.desktop = desktop ?? ChatGPTDesktopDriver()
        let support = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sira")
        self.lab = lab ?? LocalModelLab(directory: support)
        self.readQuota = readQuota
        self.sessionReady = sessionReady
        permission = ChatGPTDesktopDriver.permitted
        do {
            let file = try QueueFile(directory: support)
            self.file = file
            let stored = try file.load()
            var restored = stored
            restored.version = QueueData.currentVersion
            restored.recoverInterruptedSend()
            if restored != stored { try file.write(restored) }
            state = restored
        } catch { storageProblem = "Görev deposu açılamadı. \(error.localizedDescription)" }
    }
    func monitor() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.permission = ChatGPTDesktopDriver.permitted
                if self.state.automatic { await self.run() }
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in if self?.state.automatic == true { await self?.run() } }
        }
    }
    func refreshLocalProjects(from path: URL? = nil) async {
        guard !syncingLocal, storageProblem == nil else { return }
        syncingLocal = true
        defer { syncingLocal = false }
        let base = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let url = path ?? base.appendingPathComponent(".codex-global-state.json")
        do {
            let projects = try await Task.detached(priority: .utility) { try DesktopLocalProjects.read(from: url) }.value
            try write { $0.updateCatalog(projects, kind: .local, complete: true) }
            localProjectStatus = "\(projects.count) yerel Desktop projesi"
        } catch {
            localProjectStatus = "Yerel projeler okunamadı. \(error.localizedDescription)"
        }
    }
    func refreshCloudProjects() async {
        guard !busy, storageProblem == nil else { return }
        busy = true
        syncingCloud = true
        activity = "ChatGPT projeleri okunuyor"
        cloudProjectStatus = activity
        defer { busy = false; syncingCloud = false; activity = "" }
        do {
            let listing = try await desktop.cloudProjects()
            try write { $0.updateCatalog(listing.projects, kind: .cloud, complete: listing.complete) }
            cloudProjectStatus = listing.complete ? "\(listing.projects.count) ChatGPT projesi okundu." :
                "\(listing.projects.count) ChatGPT projesi okundu. Listenin devamı doğrulanamadı."
        } catch DesktopIssue.inactive { cloudProjectStatus = "ChatGPT projelerini okumak için Mac’in kilidini aç." }
        catch DesktopIssue.limited(let hold, _) { cloudProjectStatus = hold.reason }
        catch { cloudProjectStatus = error.localizedDescription }
    }
    private func write(_ change: (inout QueueData) throws -> Void) throws {
        guard let file, storageProblem == nil else { throw QueueError(storageProblem ?? "Görev deposu kapalı.") }
        var next = state
        try change(&next)
        guard next != state else { return }
        do { try file.write(next) }
        catch {
            storageProblem = "Kuyruk kaydedilemedi. Disk alanını ve dosya erişimini kontrol edip Kuyruk’u yeniden aç."
            throw error
        }
        state = next
    }
    @discardableResult
    func change(_ action: (inout QueueData) throws -> Void) -> Bool {
        do { try write(action); return true }
        catch { feedback = error.localizedDescription; return false }
    }
    func setAuto(_ on: Bool) {
        if !on { epoch += 1 }
        if change({ $0.automatic = on }), on { Task { await run() } }
    }
    func setHold(_ destination: Destination, until: Date?, all: Bool = false) {
        guard let until else { change { $0.holds.removeValue(forKey: destination) }; return }
        guard until > .now else { feedback = "İleri bir tarih ve saat seç."; return }
        if all || state.head?.destination == destination { epoch += 1 }
        change { state in
            for mode in all ? Destination.allCases : [destination] {
                state.holds[mode] = Hold(until: until, source: .manual, reason: "Belirlediğin yenilenme saati.")
            }
        }
    }
    func review(_ item: QueueItem, sent: Bool) {
        change { try $0.transition(item.id, from: .review, to: sent ? .sent : .queued) }
    }
    func setAccountCheck(_ enabled: Bool) {
        if state.head?.destination == .codex { epoch += 1 }
        change {
            $0.readCodexQuota = enabled
            if !enabled && $0.holds[.codex]?.source == .codexAccount { $0.holds.removeValue(forKey: .codex) }
        }
    }
    func probe(_ dest: Destination) async {
        guard !busy else { return }
        busy = true
        activity = "\(dest.name) bağlantısı deneniyor"
        defer { busy = false; activity = "" }
        do {
            try await desktop.probe(dest)
            feedback = "\(dest.name) modu ve boş yazı alanı doğrulandı."
        } catch DesktopIssue.limited(let hold, _) {
            change { $0.holds[dest] = hold }
            feedback = "\(dest.name) limit bildirdi. \(hold.reason)"
        } catch DesktopIssue.inactive {
            feedback = "Masaüstü oturumunun kilidini aç."
        } catch { feedback = error.localizedDescription }
    }

    func run(manual: Bool = false) async {
        guard !busy, storageProblem == nil, manual || (state.automatic && Date.now >= nextDispatch),
              let item = state.head, item.phase == .queued else { return }
        if let local = item.local, !item.needsDesktop {
            let previousEpoch = epoch
            let forward = await runLocal(item, on: local)
            if forward, previousEpoch == epoch, state.head?.id == item.id { await run(manual: manual) }
            return
        }
        guard sessionReady() else {
            if manual { feedback = "Göndermek için Mac’in kilidini aç." }
            return
        }
        let existing = state.holds[item.destination]
        if let hold = existing, hold.applies(at: .now) {
            let pollUnknown = hold.source == .codexAccount && hold.until == nil && state.readCodexQuota
                && (manual || lastUnknownCheck.map { Date.now.timeIntervalSince($0) >= 120 } ?? true)
            if !pollUnknown {
                if manual { feedback = hold.until.map { "Sıradaki görev \($0.formatted(date: .abbreviated, time: .shortened)) tarihinde gönderilebilir." } ?? "Bu hedef için yenilenme saati bekleniyor." }
                return
            }
        }
        busy = true
        activity = "Görev hazırlanıyor"
        defer { busy = false; activity = "" }
        let generation = epoch
        let selectedProject = state.projects.first { $0.id == item.projectID }
        func check() throws {
            guard generation == epoch, manual || state.automatic, state.head?.id == item.id else { throw CancellationError() }
            guard state.projects.first(where: { $0.id == item.projectID }) == selectedProject else { throw CancellationError() }
        }
        do {
            if item.destination == .codex && state.readCodexQuota {
                activity = "Codex kotası okunuyor"
                let quota = await readQuota()
                try check()
                switch quota {
                case .available: break
                case .blocked(let until):
                    lastUnknownCheck = .now
                    try write { $0.holds[.codex] = Hold(until: until, source: .codexAccount, reason: "Codex hesabının kullanım penceresi dolu.") }
                    return
                case .unknown where existing?.source == .codexAccount:
                    lastUnknownCheck = .now
                    try write { $0.holds[.codex] = Hold(until: nil, source: .codexAccount, reason: "Son okunan kota doluydu. Hesap iki dakika sonra yeniden kontrol edilecek.") }
                    return
                case .unknown: break // Desktop alerts and a user-set time remain available.
                }
            }
            try check()
            // Editing the pending head while the account read ran invalidates this snapshot.
            guard state.head == item else { return }
            let project = try state.checkedProject(for: item)
            try write {
                $0.holds.removeValue(forKey: item.destination)
                try $0.transition(item.id, from: .queued, to: .preparing)
            }
            activity = "\(item.destination.name) açılıyor"
            try await desktop.deliver(item.desktopSubmission, project: project, check: check) {
                try check()
                try write { try $0.transition(item.id, from: .preparing, to: .submitting) }
                activity = "Gönderim doğrulanıyor"
            }
            try write { try $0.transition(item.id, from: .submitting, to: .sent) }
            nextDispatch = Date.now.addingTimeInterval(3)
        } catch {
            guard storageProblem == nil, let phase = state.items.first(where: { $0.id == item.id })?.phase else { return }
            let afterPress = phase == .submitting
            if case DesktopIssue.limited(let hold, let unsent) = error {
                change {
                    // A time the user just chose takes precedence over a simultaneous UI alert.
                    if $0.holds[item.destination]?.source != .manual { $0.holds[item.destination] = hold }
                    try $0.transition(item.id, from: phase, to: afterPress && !unsent ? .review : .queued,
                                      note: afterPress && !unsent ? "Limit uyarısı gönderimden sonra geldi. Sohbeti kontrol et." : nil)
                    if afterPress && !unsent { $0.automatic = false }
                }
            } else if (error is CancellationError || isInactive(error)) && !afterPress {
                if phase == .preparing { change { try $0.transition(item.id, from: .preparing, to: .queued) } }
            } else {
                let note = isInactive(error) ? "Mac gönderim sırasında kilitlendi. Sohbeti kontrol et." : error.localizedDescription
                change {
                    try $0.transition(item.id, from: phase, to: afterPress ? .review : .queued, note: note)
                    $0.automatic = false
                }
                feedback = note
            }
        }
    }
    private func runLocal(_ item: QueueItem, on local: LocalTask) async -> Bool {
        busy = true
        activity = "\(local.site.name) · \(local.name) çalışıyor"
        defer { busy = false; activity = "" }
        do {
            try write { try $0.transition(item.id, from: .queued, to: .preparing) }
            let reply: LocalReply
            if let cached = item.localReply { reply = cached }
            else { reply = try await lab.generate(local, prompt: item.prompt) }
            guard !reply.answer.trimmed.isEmpty else { throw QueueError("Yerel model boş yanıt döndürdü.") }
            // Commit the model output before attempting to publish it to Desktop. Quota waits and retries reuse it.
            try write { queue in
                try queue.transition(item.id, from: .preparing, to: local.share ? .queued : .sent)
                if let i = queue.items.firstIndex(where: { $0.id == item.id }) { queue.items[i].localReply = reply }
            }
            return local.share
        } catch {
            guard storageProblem == nil else { return false }
            let transient = (error as? LabFailure)?.transient == true
            let message = error.localizedDescription
            change { queue in
                if queue.head?.id == item.id && queue.head?.phase == .preparing {
                    try queue.transition(item.id, from: .preparing, to: .queued, note: message)
                }
                if !transient { queue.automatic = false }
            }
            if transient { nextDispatch = .now.addingTimeInterval(60) } else { feedback = message }
            return false
        }
    }
    private func isInactive(_ error: Error) -> Bool {
        if case DesktopIssue.inactive = error { return true }
        return false
    }
}
