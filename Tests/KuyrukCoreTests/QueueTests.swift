import Foundation
import XCTest
@testable import KuyrukCore

final class QueueTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func testFilterCannotSkipBlockedHeadAndOrderIsGlobal() throws {
        var data = QueueData()
        let p = Group(name: "Watt2Work"), c = Group(name: "Araştırma")
        try data.saveGroup(p, kind: .project)
        try data.saveGroup(c, kind: .category)
        let a = QueueItem(prompt: "Önce", destination: .codex)
        let b = QueueItem(prompt: "Rapor\nhazırla", destination: .work, projectID: p.id, categoryIDs: [c.id])
        try data.put(a)
        try data.put(b)
        XCTAssertEqual(data.visible(history: false, destination: .work, project: p.id, category: c.id, search: "Rapor"), [b])
        data.holds[.codex] = Hold(until: now.addingTimeInterval(60), source: .manual, reason: "")
        XCTAssertNil(data.next(at: now))
        XCTAssertEqual(data.next(at: now.addingTimeInterval(60)), a)
        data.move(b.id, offset: -1)
        XCTAssertEqual(data.next(at: now), b)
    }
    func testGroupsRenameAndRemovalPreserveTasksAndOtherCategories() throws {
        var data = QueueData()
        var project = Group(name: "AOS", folder: "/tmp")
        let cat = Group(name: "Analiz"), cat2 = Group(name: "Kod")
        try data.saveGroup(project, kind: .project)
        try data.saveGroup(cat, kind: .category)
        try data.saveGroup(cat2, kind: .category)
        try data.put(QueueItem(prompt: "T", projectID: project.id, categoryIDs: [cat.id, cat2.id]))
        project.name = "AOS Lab"
        try data.saveGroup(project, kind: .project)
        XCTAssertEqual(data.projects.first?.name, "AOS Lab")
        XCTAssertEqual(data.items.first?.projectID, project.id)
        XCTAssertThrowsError(try data.saveGroup(Group(name: "  analiz "), kind: .category))
        data.removeGroup(cat.id, kind: .category)
        data.removeGroup(project.id, kind: .project)
        XCTAssertEqual(data.items.count, 1)
        XCTAssertNil(data.items[0].projectID)
        XCTAssertEqual(data.items[0].categoryIDs, [cat2.id])
    }
    func testEditableTaskAndDispatchedHistory() throws {
        var data = QueueData()
        var item = QueueItem(prompt: "ilk")
        try data.put(item)
        item.prompt = "düzeltildi"
        try data.put(item)
        try data.transition(item.id, from: .queued, to: .preparing)
        XCTAssertThrowsError(try data.put(item))
        data.remove(item.id)
        XCTAssertEqual(data.items.count, 1)
        try data.transition(item.id, from: .preparing, to: .submitting)
        try data.transition(item.id, from: .submitting, to: .sent, at: now)
        XCTAssertNil(data.head)
        XCTAssertEqual(data.visible(history: true, destination: nil, project: nil, category: nil, search: "").first?.sentAt, now)
        XCTAssertThrowsError(try data.put(QueueItem(prompt: " \n ")))
    }
    func testPersistentQueueAndCrashRecovery() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var data = QueueData()
        data.automatic = true
        let a = QueueItem(prompt: "A"), b = QueueItem(prompt: "B")
        try data.put(a); try data.put(b)
        try data.transition(a.id, from: .queued, to: .preparing)
        try data.transition(b.id, from: .queued, to: .submitting)
        data.holds[.chat] = Hold(until: now, source: .desktop, reason: "Uyarı")
        do {
            let store = try QueueFile(directory: dir)
            XCTAssertEqual(try store.load(), QueueData())
            try store.write(data)
            XCTAssertThrowsError(try QueueFile(directory: dir))
        }
        let store = try QueueFile(directory: dir)
        var loaded = try store.load()
        XCTAssertEqual(data, loaded)
        loaded.recoverInterruptedSend()
        XCTAssertEqual(loaded.items.map(\.phase), [.queued, .review])
        XCTAssertFalse(loaded.automatic)
        try Data("damaged".utf8).write(to: store.url)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: store.url), Data("damaged".utf8))
    }
}

final class LimitTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000)
    func testLaterOfTwoExhaustedWindows() {
        let input = #"{"rateLimits":{"primary":{"usedPercent":10}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":100,"resetsAt":2000},"secondary":{"usedPercent":100,"resetsAt":3000}},"spark":{"primary":{"usedPercent":100,"resetsAt":9999}}}}"#
        XCTAssertEqual(Limits.codex(Data(input.utf8), now: now), .blocked(Date(timeIntervalSince1970: 3_000)))
    }
    func testAccountUnknownAndPastResetAreNotAvailability() {
        for s in [#"{}"#, #"{"rateLimits":{"limitId":"other","primary":{"usedPercent":5}}}"#, "bad"] {
            XCTAssertEqual(Limits.codex(Data(s.utf8), now: now), .unknown)
        }
        for s in [#"{"rateLimits":{"primary":{"usedPercent":100,"resetsAt":500}}}"#,
                  #"{"rateLimits":{"rateLimitReachedType":"general"}}"#,
                  #"{"rateLimits":{"primary":{"usedPercent":100}}}"#] {
            XCTAssertEqual(Limits.codex(Data(s.utf8), now: now), .blocked(nil))
        }
        XCTAssertEqual(Limits.codex(Data(#"{"rateLimits":{"primary":{"usedPercent":62}}}"#.utf8), now: now), .available)
    }
    func testRelativeResetEnglishAndTurkish() {
        for text in ["Usage limit reached. Try again in 2 hours and 15 minutes.",
                     "Kullanım limitine ulaştın. 2 saat 15 dakika sonra tekrar dene."] {
            XCTAssertEqual(Limits.desktopAlert(text, now: now)?.until, now.addingTimeInterval(8100))
        }
        XCTAssertNil(Limits.desktopAlert("5-hour usage limit reached.", now: now)?.until)
        XCTAssertNil(Limits.desktopAlert("Rapor hazır.", now: now))
    }
    func testAbsoluteTimeMidnightAndAmbiguousDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = Date(timeIntervalSince1970: 23 * 3600)
        XCTAssertEqual(Limits.desktopAlert("Usage limit. Try again at 12:05 AM", now: start, calendar: calendar)?.until,
                       Date(timeIntervalSince1970: 86400 + 300))
        XCTAssertEqual(Limits.desktopAlert("Mesaj limitine ulaştın, yarın 11:45", now: start, calendar: calendar)?.until,
                       Date(timeIntervalSince1970: 86400 + 11 * 3600 + 45 * 60))
        XCTAssertNil(Limits.desktopAlert("Usage limit. Resets December 10 at 14:25 PST", now: start, calendar: calendar)?.until)
        XCTAssertNil(Limits.desktopAlert("Usage limit. Resets at 33:79", now: start, calendar: calendar)?.until)
        XCTAssertEqual(Limits.desktopAlert("Rate limit. Resets 2026-12-01T14:00:00Z", now: start)?.until,
                       ISO8601DateFormatter().date(from: "2026-12-01T14:00:00Z"))
    }
    func testAmbiguousMessagesAndModeLabels() {
        XCTAssertFalse(Limits.explicitlyUnsent("Your usage limit was reached."))
        XCTAssertTrue(Limits.explicitlyUnsent("Mesajın gönderilemedi."))
        XCTAssertEqual(DesktopEvidence.currentMode(label: "Modu değiştir, geçerli mod: Çalışma"), .work)
        XCTAssertEqual(DesktopEvidence.currentMode(label: "Switch mode, current mode: Codex"), .codex)
        XCTAssertNil(DesktopEvidence.currentMode(label: "Switch to Work"))
        XCTAssertNil(DesktopEvidence.namedMode("ChatGPT"))
        XCTAssertFalse(DesktopEvidence.isSendButton("Send feedback"))
        XCTAssertFalse(DesktopEvidence.isSendButton("Gönderiyi paylaş"))
        XCTAssertTrue(DesktopEvidence.isSendButton("Mesaj gönder"))
    }
    func testResetSuccessDoesNotBecomeANewLimit() {
        for label in ["Kullanım limitleri sıfırlandı", "Your usage limits have reset.", "Approaching your usage limit"] {
            XCTAssertNil(Limits.desktopAlert(label, now: now))
        }
        XCTAssertNotNil(Limits.desktopAlert("Limite ulaşıldı. Yarın 14:30 sonrasında tekrar dene.", now: now)?.until)
    }
}
