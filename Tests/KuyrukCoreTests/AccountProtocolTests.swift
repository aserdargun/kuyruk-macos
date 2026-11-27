import XCTest
import KuyrukCore
@testable import Kuyruk

final class AccountProtocolTests: XCTestCase {
    func testSubprocessNegotiatesBeforeReadingQuota() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("codex-fixture")
        let script = #"""
        #!/bin/sh
        [ "$1" = "app-server" ] && [ "$3" = "stdio://" ] || exit 1
        IFS= read -r hello
        case "$hello" in *'"initialize"'*) ;; *) exit 2 ;; esac
        echo '{"id":1,"result":{"userAgent":"fixture"}}'
        IFS= read -r notified
        case "$notified" in *'"initialized"'*) ;; *) exit 3 ;; esac
        IFS= read -r request
        case "$request" in *'rateLimits'*'read'*) ;; *) exit 4 ;; esac
        echo '{"method":"unrelated","params":{}}'
        echo '{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":44,"resetsAt":1800000000}}}}'
        """#
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        XCTAssertEqual(try CodexAccount.query(cli), .available)
    }
}
