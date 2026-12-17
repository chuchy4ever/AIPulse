import Foundation
import XCTest
@testable import AIPulseCore

final class CLIAuthProbeTests: XCTestCase {
    private func probe(binary: String, arguments: [String], timeout: Duration = .seconds(10)) -> CLIAuthProbe {
        CLIAuthProbe(
            timeout: timeout,
            argumentsOverride: arguments,
            resolveExecutable: { _ in URL(fileURLWithPath: binary) }
        )
    }

    func testReturnsOutputWhenProcessExits() async {
        let result = await Task.detached {
            await self.probe(binary: "/bin/echo", arguments: ["Logged in using ChatGPT"]).codex()
        }.value
        XCTAssertEqual(
            result,
            ProviderAuth(loggedIn: true, email: nil, subscriptionType: nil, method: "ChatGPT", account: nil)
        )
    }

    func testReturnsNilAfterTimeoutWhenProcessHangs() async {
        let started = Date()
        let result = await Task.detached {
            await self.probe(binary: "/bin/sleep", arguments: ["30"], timeout: .milliseconds(500)).codex()
        }.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(
            result,
            ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: nil, account: nil)
        )
    }

    func testReturnsWhenChildKeepsPipeOpen() async {
        let started = Date()
        let result = await Task.detached {
            await self.probe(
                binary: "/bin/sh",
                arguments: ["-c", "sleep 30 &"],
                timeout: .milliseconds(500)
            ).codex()
        }.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(
            result,
            ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: nil, account: nil)
        )
    }
}
