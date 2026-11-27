import XCTest
import KuyrukCore
@testable import Kuyruk

@MainActor
private final class FixtureDesktop: DesktopSending {
    enum Outcome { case accepted, failedBefore, rejected, interrupted, ambiguousLimit, preLimit }
    var outcome = Outcome.accepted
    var sent: [QueueItem] = []
    var folder: String?
    var onPrepare: (() async -> Void)?
    var deliveredProject: KuyrukCore.Group?
    var catalog = CloudProjectList(projects: [], complete: true)
    func cloudProjects() async throws -> CloudProjectList { catalog }
    func deliver(_ item: QueueItem, project: KuyrukCore.Group?, check: () throws -> Void, beforePress: () throws -> Void) async throws {
        self.folder = project?.folder
        self.deliveredProject = project
        let limit = Hold(until: Date.now.addingTimeInterval(1800), source: .desktop, reason: "Usage limit")
        await onPrepare?()
        try check()
        if outcome == .failedBefore { throw QueueError("Odak değişti") }
        if outcome == .preLimit { throw DesktopIssue.limited(limit, definitelyUnsent: true) }
        try beforePress()
        sent.append(item)
        switch outcome {
        case .rejected: throw DesktopIssue.limited(limit, definitelyUnsent: true)
        case .ambiguousLimit: throw DesktopIssue.limited(limit, definitelyUnsent: false)
        case .interrupted: throw QueueError("Teslim belirsiz")
        default: return
        }
    }
    func probe(_ destination: Destination) async throws {}
}

@MainActor
final class RunnerTests: XCTestCase {
    private var dir: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func fixture(_ folder: URL, _ desktop: FixtureDesktop,
                         quota: @escaping () async -> CodexAllowance = { .available }) -> AppModel {
        AppModel(directory: folder, desktop: desktop, readQuota: quota, sessionReady: { true })
    }
    func testThreeDestinationsSentInQueueOrderWithProjectFolder() async throws {
        let folder = dir; defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop(), project = Group(name: "AOS", folder: "/tmp/AOS")
        let model = fixture(folder, desktop)
        model.change { try $0.saveGroup(project, kind: .project) }
        for dest in [Destination.chat, .work, .codex] { model.change { try $0.put(QueueItem(prompt: dest.name, destination: dest, projectID: project.id)) } }
        for _ in 0..<3 { await model.run(manual: true) }
        XCTAssertEqual(desktop.sent.map(\.destination), [.chat, .work, .codex])
        XCTAssertEqual(desktop.folder, project.folder)
        XCTAssertTrue(model.state.items.allSatisfy { $0.phase == .sent })
    }
    func testNaturalResetWakesAutomaticQueueAndDoesNotRunBeforeReset() async {
        let folder = dir; defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop()
        var allowance: CodexAllowance = .blocked(.now.addingTimeInterval(1000))
        let model = fixture(folder, desktop) { allowance }
        model.change { try $0.put(QueueItem(prompt: "A", destination: .codex)); $0.automatic = true }
        await model.run()
        XCTAssertTrue(desktop.sent.isEmpty)
        allowance = .available
        await model.run()
        XCTAssertTrue(desktop.sent.isEmpty)
        model.change { $0.holds[.codex]?.until = .now.addingTimeInterval(-1) }
        await model.run()
        XCTAssertEqual(desktop.sent.count, 1)
        XCTAssertNil(model.state.holds[.codex])
    }
    func testExpiredKnownQuotaNeedsPositiveAccountRead() async {
        let folder = dir; defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop()
        let model = fixture(folder, desktop) { .unknown }
        model.change {
            try $0.put(QueueItem(prompt: "A", destination: .codex))
            $0.holds[.codex] = Hold(until: .distantPast, source: .codexAccount, reason: "")
            $0.automatic = true
        }
        await model.run()
        XCTAssertTrue(desktop.sent.isEmpty)
        XCTAssertNil(model.state.holds[.codex]?.until)
        XCTAssertEqual(model.state.holds[.codex]?.source, .codexAccount)
    }
    func testFutureManualHoldBlocksBothAutomaticAndManualSubmission() async {
        let folder = dir; defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop(), model = fixture(folder, desktop)
        model.change { try $0.put(QueueItem(prompt: "A", destination: .chat)); try $0.put(QueueItem(prompt: "B")); $0.automatic = true }
        model.setHold(.chat, until: .now.addingTimeInterval(600))
        await model.run(); await model.run(manual: true)
        XCTAssertTrue(desktop.sent.isEmpty)
        model.change { $0.holds[.chat]?.until = .distantPast }
        await model.run()
        XCTAssertEqual(desktop.sent.map(\.prompt), ["A"])
    }
    func testClearRejectionAndAmbiguousDeliveryRecoverDifferently() async {
        for outcome in [FixtureDesktop.Outcome.rejected, .preLimit, .ambiguousLimit, .interrupted, .failedBefore] {
            let folder = dir; defer { try? FileManager.default.removeItem(at: folder) }
            let desktop = FixtureDesktop(), model = fixture(folder, desktop)
            desktop.outcome = outcome
            model.change { try $0.put(QueueItem(prompt: "A")); $0.automatic = true }
            await model.run()
            let needsReview = outcome == .ambiguousLimit || outcome == .interrupted
            XCTAssertEqual(model.state.head?.phase, needsReview ? .review : .queued)
            if outcome != .failedBefore && outcome != .interrupted { XCTAssertEqual(model.state.holds[.work]?.source, .desktop) }
            if needsReview {
                await model.run(manual: true)
                XCTAssertEqual(desktop.sent.count, 1)
                model.review(model.state.head!, sent: true)
                XCTAssertNil(model.state.head)
            }
        }
    }
    func testReentryDuringPreparationAndPauseBeforePress() async {
        let folder = dir; defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop(), model = fixture(folder, desktop)
        model.change { try $0.put(QueueItem(prompt: "A")); $0.automatic = true }
        desktop.onPrepare = { await model.run(manual: true); model.setAuto(false) }
        await model.run()
        XCTAssertTrue(desktop.sent.isEmpty)
        XCTAssertEqual(model.state.head?.phase, .queued)
        desktop.onPrepare = nil
        await model.run(manual: true)
        XCTAssertEqual(desktop.sent.count, 1)
    }
    func testLockedDesktopLeavesAutomaticQueueArmed() async {
        let folder = dir; defer { try? FileManager.default.removeItem(at: folder) }
        var awake = false
        let desktop = FixtureDesktop()
        let model = AppModel(directory: folder, desktop: desktop, readQuota: { .available }, sessionReady: { awake })
        model.change { try $0.put(QueueItem(prompt: "A")); $0.automatic = true }
        await model.run(); XCTAssertTrue(desktop.sent.isEmpty)
        awake = true
        await model.run(); XCTAssertEqual(desktop.sent.count, 1)
    }

    func testVersionOneBacklogSurvivesRenameAndKeepsItsReferences() async throws {
        let folder = dir
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = Group(name: "Önceki proje", folder: "/tmp/onceki")
        let category = Group(name: "Araştırma")
        let item = QueueItem(prompt: "Taslağı düzenle", destination: .work, projectID: local.id, categoryIDs: [category.id])
        var old = QueueData()
        old.version = 1
        try old.saveGroup(local, kind: .project)
        try old.saveGroup(category, kind: .category)
        try old.put(item)
        old.holds[.work] = Hold(until: .distantFuture, source: .manual, reason: "Yenilenme")
        do { try QueueFile(directory: folder).write(old) }
        do {
            let model = fixture(folder, FixtureDesktop())
            XCTAssertNil(model.storageProblem)
            XCTAssertEqual(model.state.version, QueueData.currentVersion)
            XCTAssertEqual(model.state.items.first, item)
            XCTAssertEqual(model.state.projects.first, local)
            XCTAssertEqual(model.state.categories.first, category)
            XCTAssertEqual(model.state.holds, old.holds)
        }
        let reopened = try QueueFile(directory: folder).load()
        XCTAssertEqual(reopened.version, QueueData.currentVersion)
        XCTAssertEqual(try reopened.checkedProject(for: reopened.items[0]), local)
    }

    func testCatalogRefreshAndSendingUseTheSelectedDesktopIdentity() async throws {
        let folder = dir
        defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop(), model = fixture(folder, desktop)
        let cloud = DesktopProject(kind: .cloud, key: "g-p-123", name: "Aynı ad")
        let catalog = folder.appendingPathComponent("projects.json")
        try Data(#"{"local-projects":{"l1":{"id":"l1","name":"Aynı ad","rootPaths":["/dev/lab"]}}}"#.utf8).write(to: catalog)
        await model.refreshLocalProjects(from: catalog)
        desktop.catalog = CloudProjectList(projects: [cloud], complete: true)
        await model.refreshCloudProjects()
        let local = try XCTUnwrap(model.state.projects.first { $0.desktop?.kind == .local })
        let remote = try XCTUnwrap(model.state.projects.first { $0.desktop?.kind == .cloud })
        for (destination, source) in [(Destination.chat, remote), (.work, local), (.codex, local), (.work, remote)] {
            XCTAssertTrue(model.change { try $0.put(QueueItem(prompt: "Kaynakları özetle", destination: destination, projectID: source.id)) })
            await model.run(manual: true)
            XCTAssertEqual(desktop.deliveredProject?.desktop, source.desktop)
        }
        XCTAssertEqual(desktop.sent.count, 4)
        XCTAssertTrue(model.state.items.allSatisfy { $0.phase == .sent })
    }

    func testMissingProjectLeavesQueueAtItsHeadAndNeverFallsBack() async throws {
        let folder = dir
        defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop(), model = fixture(folder, desktop)
        let remote = DesktopProject(kind: .cloud, key: "project", name: "Rapor")
        desktop.catalog = CloudProjectList(projects: [remote], complete: true)
        await model.refreshCloudProjects()
        let id = try XCTUnwrap(model.state.projects.first?.id)
        let item = QueueItem(prompt: "Raporu yaz", destination: .work, projectID: id)
        model.change { try $0.put(item); try $0.put(QueueItem(prompt: "Sıradaki")); $0.automatic = true }
        desktop.catalog = CloudProjectList(projects: [], complete: true)
        await model.refreshCloudProjects()
        await model.run()
        XCTAssertTrue(desktop.sent.isEmpty)
        XCTAssertEqual(model.state.head?.id, item.id)
        XCTAssertEqual(model.state.head?.phase, .queued)
        XCTAssertFalse(model.state.automatic)
    }

    func testLocalOnlyTaskRunsWhileDesktopIsLockedAndQuotaIsFull() async throws {
        let folder = dir
        defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop()
        var requests: [LabSite] = []
        let lab = LocalModelLab(directory: folder) { choice, prompt in
            requests.append(choice.site)
            return LocalReply(answer: prompt + " tamam", engine: "llama.cpp", name: choice.name)
        }
        let model = AppModel(directory: folder, desktop: desktop, lab: lab, readQuota: { XCTFail("Unexpected quota read"); return .unknown }, sessionReady: { false })
        for site in LabSite.allCases {
            var item = QueueItem(prompt: site.name, destination: .codex)
            item.local = LocalTask(site: site, model: "GGUF:lab.gguf", name: "Lab")
            XCTAssertTrue(model.change { try $0.put(item); $0.holds[.codex] = Hold(until: .distantFuture, source: .manual, reason: "Limit") })
        }
        await model.run(manual: true)
        await model.run(manual: true)
        XCTAssertEqual(requests, [.cachyos, .macLab])
        XCTAssertEqual(model.state.items.map { $0.localReply?.answer }, ["CachyOS tamam", "mac-lab tamam"])
        XCTAssertTrue(model.state.items.allSatisfy { $0.phase == .sent })
        XCTAssertTrue(desktop.sent.isEmpty)
        XCTAssertNotNil(model.state.holds[.codex])
        XCTAssertTrue(model.state.visible(history: true, destination: .codex, project: nil, category: nil, search: "").isEmpty)
    }

    func testLocalHandoffSurvivesQuotaWaitAndRestartWithoutRunningModelTwice() async throws {
        let folder = dir
        defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop()
        var runs = 0
        let lab = LocalModelLab(directory: folder) { choice, _ in
            runs += 1
            return LocalReply(answer: "Yerel hesaplama sonucu", engine: "Ollama", name: choice.name)
        }
        let project = Group(name: "Proje")
        var item = QueueItem(prompt: "Say", destination: .work, projectID: project.id)
        item.local = LocalTask(site: .macLab, model: "Ollama:lab/latest", name: "Lab", share: true)
        do {
            let model = AppModel(directory: folder, desktop: desktop, lab: lab, sessionReady: { true })
            model.change { try $0.saveGroup(project, kind: .project); try $0.put(item)
                $0.holds[.work] = Hold(until: .distantFuture, source: .manual, reason: "Limit")
                $0.automatic = true
            }
            await model.run()
            XCTAssertEqual(model.state.head?.localReply?.answer, "Yerel hesaplama sonucu")
            XCTAssertEqual(model.state.head?.phase, .queued)
            XCTAssertTrue(desktop.sent.isEmpty)
        }
        let again = AppModel(directory: folder, desktop: desktop, lab: lab, sessionReady: { true })
        again.change { $0.holds[.work]?.until = .distantPast }
        await again.run()
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(desktop.sent.count, 1)
        XCTAssertEqual(desktop.deliveredProject?.id, project.id)
        XCTAssertTrue(desktop.sent[0].prompt.contains("Yerel hesaplama sonucu"))
        XCTAssertTrue(desktop.sent[0].prompt.contains("Say"))
        XCTAssertEqual(again.state.items[0].prompt, "Say")
        XCTAssertNil(again.state.head)
    }

    func testOfflineModelRetainsQueueAndDoesNotSendToChatGPT() async {
        let folder = dir
        defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = FixtureDesktop()
        var attempts = 0
        let lab = LocalModelLab(directory: folder) { _, _ in
            attempts += 1
            throw LabFailure(message: "Cihaz çevrimdışı", transient: true)
        }
        let model = AppModel(directory: folder, desktop: desktop, lab: lab, sessionReady: { true })
        var item = QueueItem(prompt: "Görev")
        item.local = LocalTask(site: .cachyos, model: "HF:lab", name: "Lab", share: true)
        model.change { try $0.put(item); $0.automatic = true }
        await model.run()
        await model.run()
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(model.state.head?.phase, .queued)
        XCTAssertTrue(model.state.automatic)
        XCTAssertNil(model.state.head?.localReply)
        XCTAssertTrue(desktop.sent.isEmpty)
    }

    func testEditingPromptOrModelInvalidatesOnlyThePreviousInference() throws {
        var queue = QueueData()
        var item = QueueItem(prompt: "Bir")
        item.local = LocalTask(site: .macLab, model: "GGUF:x", name: "x", share: true)
        try queue.put(item)
        let reply = LocalReply(answer: "1", engine: "llama.cpp", name: "x")
        queue.items[0].localReply = reply
        item.title = "Başlık"
        item.local?.share = false
        try queue.put(item)
        XCTAssertEqual(queue.items[0].localReply, reply)
        item.prompt = "İki"
        try queue.put(item)
        XCTAssertNil(queue.items[0].localReply)
        queue.items[0].localReply = reply
        item.local?.site = .cachyos
        try queue.put(item)
        XCTAssertNil(queue.items[0].localReply)
    }

    func testConnectionSettingsPersistPerHostAndRejectInvalidRoutes() throws {
        let folder = dir
        defer { try? FileManager.default.removeItem(at: folder) }
        let lab = LocalModelLab(directory: folder)
        var mac = lab.connection(.macLab)
        mac.host = "user@mac-lab"
        mac.mount = "/Volumes/kioxia-data"
        mac.ports = [12345]
        try lab.save(mac, site: .macLab)
        let reload = LocalModelLab(directory: folder)
        XCTAssertEqual(reload.connection(.macLab), mac)
        XCTAssertEqual(reload.connection(.cachyos).host, "cachyos")
        mac.host = "-bad"
        XCTAssertThrowsError(try reload.save(mac, site: .macLab))
        XCTAssertEqual(reload.connection(.macLab).host, "user@mac-lab")
    }
}
