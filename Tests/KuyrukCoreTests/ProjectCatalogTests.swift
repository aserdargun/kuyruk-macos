import XCTest
import KuyrukCore

final class ProjectCatalogTests: XCTestCase {
    func testDesktopOrderPinsRootsAndUnorderedProjects() throws {
        let bytes = Data(#"""
            {"project-order":["b","unknown","b","a"],"pinned-project-ids":["b"],"local-projects":{
              "a":{"id":"a","name":"Akış","rootPaths":["/work/a"]},
              "b":{"id":"b","name":"Deneme","rootPaths":["/work/a","/work/b","relative"]},
              "c":{"id":"c","name":"Adsız","rootPaths":[],"updatedAt":17}}}
            """#.utf8)
        let rows = try DesktopLocalProjects.decode(bytes)
        XCTAssertEqual(rows.map(\.key), ["b", "a", "c"])
        XCTAssertEqual(rows.map(\.pinned), [true, false, false])
        XCTAssertEqual(rows[0].roots, ["/work/a", "/work/b"])
        XCTAssertEqual(rows[1].name, "Akış")
    }

    func testAbsentOrCorruptRecordsDoNotMasqueradeAsAnEmptyCatalog() throws {
        XCTAssertThrowsError(try DesktopLocalProjects.decode(Data("{}".utf8)))
        XCTAssertThrowsError(try DesktopLocalProjects.decode(Data(#"{"local-projects":{"bad":false}}"#.utf8)))
        XCTAssertEqual(try DesktopLocalProjects.decode(Data(#"{"local-projects":{}}"#.utf8)), [])
    }

    func testLegacyPathsUpgradeWithoutBreakingTaskAssociation() throws {
        let bytes = Data(#"""
            {"electron-saved-workspace-roots":["/dev/lab","/dev/lab","relative","/dev/other"],
             "electron-workspace-root-labels":{"/dev/lab":"Lab"}}
            """#.utf8)
        let old = try DesktopLocalProjects.decode(bytes)
        XCTAssertEqual(old.map(\.name), ["Lab", "other"])
        var queue = QueueData()
        queue.updateCatalog(old, kind: .local, complete: true)
        let item = QueueItem(prompt: "test", destination: .codex, projectID: queue.projects[0].id)
        try queue.put(item)
        let renamed = DesktopProject(kind: .local, key: "desktop-123", name: "Yeni lab", roots: ["/dev/lab"])
        queue.updateCatalog([renamed], kind: .local, complete: true)
        XCTAssertEqual(queue.projects.count, 1)
        XCTAssertEqual(try queue.checkedProject(for: item)?.desktop, renamed)
        XCTAssertEqual(queue.items[0].projectID, queue.projects[0].id)
    }

    func testThreeOriginsWithOneNameAndRenamedRemoteProjectKeepIdentity() throws {
        var queue = QueueData()
        let own = Group(name: "Ortak")
        try queue.saveGroup(own, kind: .project)
        let cloud = DesktopProject(kind: .cloud, key: "g-p-1", name: "Ortak")
        let local = DesktopProject(kind: .local, key: "1", name: "Ortak", roots: ["/dev/ortak"])
        queue.updateCatalog([cloud, cloud], kind: .cloud, complete: true)
        queue.updateCatalog([local], kind: .local, complete: true)
        XCTAssertEqual(Set(queue.projects.map(\.id)).count, 3)
        let item = QueueItem(prompt: "Özetle", destination: .chat, projectID: queue.projects[1].id)
        try queue.put(item)
        var renamed = cloud
        renamed.name = "Yeni ad"
        queue.updateCatalog([renamed], kind: .cloud, complete: true)
        XCTAssertEqual(queue.projects.map(\.name), ["Ortak", "Yeni ad", "Ortak"])
        XCTAssertEqual(try queue.checkedProject(for: item)?.desktop, renamed)
        queue.removeGroup(item.projectID!, kind: .project)
        XCTAssertEqual(try queue.checkedProject(for: item)?.desktop, renamed)
        var incompatible = item
        incompatible.destination = .codex
        XCTAssertThrowsError(try queue.put(incompatible))
    }

    func testIncompleteSnapshotPreservesProjectsAndACompleteRemovalBlocksPendingWork() throws {
        var queue = QueueData()
        let one = DesktopProject(kind: .cloud, key: "one", name: "Bir")
        let two = DesktopProject(kind: .cloud, key: "two", name: "İki")
        queue.updateCatalog([one, two], kind: .cloud, complete: true)
        let item = QueueItem(prompt: "Özetle", destination: .work, projectID: queue.projects[0].id)
        try queue.put(item)
        queue.updateCatalog([], kind: .cloud, complete: false)
        XCTAssertEqual(queue.projects.count, 2)
        XCTAssertEqual(try queue.checkedProject(for: item)?.desktop, one)
        queue.updateCatalog([], kind: .cloud, complete: true)
        XCTAssertEqual(queue.projects.count, 1)
        XCTAssertEqual(queue.projects[0].desktop?.available, false)
        XCTAssertThrowsError(try queue.checkedProject(for: item))
        queue.updateCatalog([one], kind: .cloud, complete: true)
        XCTAssertEqual(try queue.checkedProject(for: item)?.desktop, one)
        XCTAssertEqual(queue.items[0].projectID, queue.projects[0].id)
    }
}
