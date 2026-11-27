import XCTest
import ApplicationServices
import KuyrukCore
@testable import Kuyruk

final class ProjectControlTests: XCTestCase {
    private let element = AXUIElementCreateApplication(getpid())
    private let keyA = "g-p-1234567890abcdef12345678"
    private let keyB = "g-p-abcdef1234567890abcdef12"
    private func node(_ role: String, _ parent: Int? = nil, _ label: String = "", placeholder: String = "",
                      html: String = "", identifier: String = "", url: String? = nil) -> AXNode {
        AXNode(element: element, parent: parent, role: role, subrole: "", htmlRole: html, identifier: identifier, textValue: "",
               placeholder: placeholder, labels: label.isEmpty ? [] : [label], classes: "", selected: false, enabled: true,
               link: url.flatMap(URL.init(string:)))
    }
    private func tree(_ nodes: [AXNode]) -> AXTree {
        var result = AXTree(window: element)
        result.nodes = nodes
        return result
    }

    func testPickerReadsOnlyProjectRowsAndTheirStableIdentities() throws {
        let view = tree([node("AXWebArea"), node("AXGroup", 0, html: "navigation"),
                         node("AXLink", 1, "Geçmiş sohbet"), node("AXDialog", 0),
                         node("AXTextField", 3, placeholder: "Proje ara…"),
                         node("AXMenuItem", 3, url: "https://chatgpt.com/g/\(keyA)-laboratuvar/project"),
                         node("AXStaticText", 5, "📁"), node("AXStaticText", 5, "Laboratuvar"),
                         node("AXButton", 3, "Yeni proje"), node("AXMenuItem", 3, "Proje yok"),
                         node("AXListBoxOption", 3, "Finans", identifier: "picker-\(keyB)")])
        let menu = try XCTUnwrap(view.projectMenu())
        XCTAssertEqual(menu.options.map(\.name), ["Laboratuvar", "Finans"])
        XCTAssertEqual(menu.options.compactMap(\.key), [keyA, keyB])
        XCTAssertEqual(menu.search, 4)
        XCTAssertFalse(menu.empty)
        XCTAssertNil(view.projectTrigger())
    }

    func testDuplicateNamesRequireAnIdentityAndPartialNamesAreNotEnough() throws {
        let view = tree([node("AXDialog"), node("AXTextField", 0, placeholder: "Search projects"),
                         node("AXMenuItem", 0, "Lab", url: "https://chatgpt.com/g/\(keyA)-lab/project"),
                         node("AXMenuItem", 0, "Lab", url: "https://chatgpt.com/g/\(keyB)-lab/project"),
                         node("AXMenuItem", 0, "Tek")])
        let menu = try XCTUnwrap(view.projectMenu())
        let byName = DesktopProject(kind: .cloud, key: DesktopProject.nameKey("Lab"), name: "Lab")
        XCTAssertThrowsError(try menu.choice(for: byName, truncated: false))
        let byID = DesktopProject(kind: .cloud, key: keyB, name: "Lab")
        XCTAssertEqual(try menu.choice(for: byID, truncated: false)?.node, 3)
        let unknownID = DesktopProject(kind: .cloud, key: "g-p-unknown", name: "Tek")
        XCTAssertNil(try menu.choice(for: unknownID, truncated: false))
        let byUniqueName = DesktopProject(kind: .cloud, key: DesktopProject.nameKey("Tek"), name: "Tek")
        XCTAssertEqual(try menu.choice(for: byUniqueName, truncated: false)?.node, 4)
        XCTAssertThrowsError(try menu.choice(for: byUniqueName, truncated: true))
    }

    func testActiveComposerProjectAndConflictsWithSidebarOrWrongPage() {
        let ref = DesktopProject(kind: .cloud, key: keyA, name: "Lab")
        var view = tree([node("AXWebArea"), node("AXGroup", 0, html: "navigation"),
                         node("AXButton", 1, "Projeyi değiştir: Lab"), node("AXLink", 1, "Lab", url: "https://chatgpt.com/g/\(keyA)/project")])
        XCTAssertFalse(view.confirmsProject(ref))
        view.nodes.append(node("AXButton", 0, "Projeyi değiştir: Lab"))
        XCTAssertTrue(view.confirmsProject(ref))
        view.nodes[0].link = URL(string: "https://chatgpt.com/g/\(keyB)-lab/project")
        XCTAssertFalse(view.confirmsProject(ref))
        view.nodes[0].link = URL(string: "https://chatgpt.com/g/\(keyA)-lab/project")
        XCTAssertTrue(view.confirmsProject(ref))
        XCTAssertNil(AXTree.cloudKey(URL(string: "https://example.com/g/\(keyA)/project")))
    }

    func testLocalSameNameUsesFolderAndCannotMatchCloudRow() throws {
        let view = tree([node("AXMenu"), node("AXTextField", 0, placeholder: "Search projects"), node("AXRow", 0),
                         node("AXStaticText", 2, "Lab"), node("AXStaticText", 2, "/work/a"),
                         node("AXMenuItem", 0, "Lab", url: "https://chatgpt.com/g/\(keyA)/project")])
        let menu = try XCTUnwrap(view.projectMenu())
        let local = DesktopProject(kind: .local, key: "local-1", name: "Lab", roots: ["/work/a"])
        XCTAssertEqual(try menu.choice(for: local, truncated: false)?.node, 2)
        var other = local
        other.roots = ["/work/b"]
        XCTAssertNil(try menu.choice(for: other, truncated: false))
        XCTAssertFalse(tree([node("AXButton", nil, "Project: Lab")]).confirmsLocalRoot(local))
        XCTAssertTrue(tree([node("AXButton", nil, "Project: Lab", url: "file:///work/a")]).confirmsLocalRoot(local))
    }

    func testEmptyLoadingAndUnknownPickerAreDistinguished() throws {
        var view = tree([node("AXDialog"), node("AXTextField", 0, placeholder: "Proje ara"), node("AXStaticText", 0, "Proje yok")])
        XCTAssertTrue(try XCTUnwrap(view.projectMenu()).empty)
        view.nodes[2] = node("AXStaticText", 0, "Projeler yükleniyor")
        XCTAssertTrue(try XCTUnwrap(view.projectMenu()).loading)
        view.nodes[1] = node("AXTextField", 0, placeholder: "Sohbet ara")
        XCTAssertNil(view.projectMenu())
    }

    func testSidebarFallbackUsesProjectHomeLinksOnly() {
        let view = tree([node("AXWebArea"), node("AXGroup", 0, html: "navigation"),
                         node("AXLink", 1, "Proje: Arşiv", url: "https://chatgpt.com/g/\(keyA)-arsiv/project"),
                         node("AXLink", 1, "Eski sohbet", url: "https://chatgpt.com/g/\(keyA)-arsiv/c/1234"),
                         node("AXLink", 1, "Dış bağlantı", url: "https://example.org/g/\(keyB)/project"),
                         node("AXLink", 0, "Mesaj içindeki proje", url: "https://chatgpt.com/g/\(keyB)/project")])
        XCTAssertEqual(view.sidebarProjectHomes().map(\.name), ["Arşiv"])
        XCTAssertEqual(view.sidebarProjectHomes().compactMap(\.key), [keyA])
    }

    func testOpeningThePickerCannotRemoveTheActiveProject() {
        var view = tree([node("AXButton", nil, "Projeyi kaldır: Plan")])
        XCTAssertNil(view.projectTrigger())
        view.nodes.append(node("AXButton", nil, "Projeyi değiştir: Plan"))
        XCTAssertEqual(view.projectTrigger(), 1)
    }

    func testSameNameInTwoLabeledSectionsBelongsToTheSelectedSource() throws {
        let view = tree([node("AXDialog"), node("AXTextField", 0, placeholder: "Proje ara"),
                         node("AXGroup", 0, "ChatGPT projeleri"), node("AXMenuItem", 2, "Deneme"),
                         node("AXGroup", 0, "Yerel projeler"), node("AXMenuItem", 4, "Deneme")])
        let menu = try XCTUnwrap(view.projectMenu())
        let cloud = DesktopProject(kind: .cloud, key: DesktopProject.nameKey("Deneme"), name: "Deneme")
        let local = DesktopProject(kind: .local, key: "local-id", name: "Deneme")
        XCTAssertEqual(try menu.choice(for: cloud, truncated: false)?.node, 3)
        XCTAssertEqual(try menu.choice(for: local, truncated: false)?.node, 5)
    }
}
