import XCTest
import ApplicationServices
import KuyrukCore
@testable import Kuyruk

final class DesktopTreeTests: XCTestCase {
    private let local = AXUIElementCreateApplication(getpid())
    private func node(_ role: String, parent: Int? = nil, label: String = "", html: String = "", value: String = "") -> AXNode {
        AXNode(element: local, parent: parent, role: role, subrole: "", htmlRole: html, identifier: "", textValue: value,
               placeholder: "", labels: label.isEmpty ? [] : [label], classes: "", selected: false, enabled: true)
    }
    func testThreeWayMenuDistinguishesChatFromWorkspaceSwitcher() {
        var tree = AXTree(window: local)
        tree.nodes = [node("AXMenu"), node("AXMenuItem", parent: 0, label: "ChatGPT"),
                      node("AXMenuItem", parent: 0, label: "Codex")]
        XCTAssertNil(tree.globalMenuChoice(.chat))
        tree.nodes.append(node("AXMenuItem", parent: 0, label: "ChatGPT Çalışma"))
        XCTAssertEqual(tree.globalMenuChoice(.chat)?.labels, ["ChatGPT"])
        XCTAssertEqual(tree.globalMenuChoice(.work)?.labels, ["ChatGPT Çalışma"])
        tree.nodes.append(node("AXButton", label: "Modu değiştir, geçerli mod: Çalışma"))
        XCTAssertEqual(tree.mode(), .work)
    }
    func testOnlyUniqueComposerSendButtonCanBePressed() {
        var tree = AXTree(window: local)
        tree.nodes = [node("AXWebArea"), node("AXTextArea", parent: 0, value: "Görev"),
                      node("AXButton", parent: 0, label: "Send feedback"), node("AXButton", parent: 0, label: "Mesaj gönder")]
        XCTAssertEqual(tree.sendButton(near: 1)?.labels, ["Mesaj gönder"])
        tree.nodes.append(node("AXButton", parent: 0, label: "Send"))
        XCTAssertNil(tree.sendButton(near: 1))
    }
    func testPromptAndSidebarAreNotReceiptOrQuotaAlerts() {
        let phrase = "Usage limit reached. Try again in 20 minutes."
        var tree = AXTree(window: local)
        tree.nodes = [node("AXWebArea"), node("AXTextArea", parent: 0, value: phrase),
                      node("AXStaticText", parent: 1, value: phrase), node("AXButton", parent: 0),
                      node("AXStaticText", parent: 3, value: phrase)]
        XCTAssertFalse(tree.echoed(phrase, editor: 1))
        XCTAssertNil(tree.limit())
        tree.nodes.append(node("AXGroup", parent: 0, html: "alert"))
        tree.nodes.append(node("AXStaticText", parent: 5, value: phrase))
        XCTAssertFalse(tree.echoed(phrase, editor: 1))
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(tree.limit(now: now)?.until, now.addingTimeInterval(1200))
    }
}
