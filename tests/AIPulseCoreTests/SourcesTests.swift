import Foundation
import XCTest
@testable import AIPulseCore

final class SourcesTests: XCTestCase {
    private let anthropicStatus = ServiceStatus(
        indicator: "none",
        description: "All Systems Operational",
        components: [
            ServiceComponent(id: "a1", name: "claude.ai", status: "operational"),
            ServiceComponent(id: "a2", name: "Claude Code", status: "degraded_performance"),
        ],
        incidents: [
            ServiceIncident(name: "Elevated errors on Claude Code", status: "resolved", impact: "minor"),
        ]
    )

    private func fixtureData() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "statuspage-summary", withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testParsesFixtureWithoutGroupComponents() throws {
        XCTAssertEqual(StatusPageClient.parse(try fixtureData()), anthropicStatus)
    }

    func testInvalidJSONIsNil() {
        XCTAssertNil(StatusPageClient.parse(Data("not json".utf8)))
    }

    func testMissingStatusDefaultsToUnknown() {
        XCTAssertEqual(
            StatusPageClient.parse(Data("{}".utf8)),
            ServiceStatus(indicator: "unknown", description: "", components: [], incidents: [])
        )
    }

    func testFetchReturnsStatusOn200AndNilOn503() async throws {
        let data = try fixtureData()
        let client = StatusPageClient(session: StubURLProtocol.session())

        StubURLProtocol.install { request in StubURLProtocol.reply(200, data, for: request) }
        let ok = await client.fetch(StatusPageClient.anthropic)
        XCTAssertEqual(ok, anthropicStatus)

        StubURLProtocol.install { request in StubURLProtocol.reply(503, Data(), for: request) }
        let failed = await client.fetch(StatusPageClient.anthropic)
        XCTAssertNil(failed)
    }

    func testParseCodexChatGPTWithAccount() {
        XCTAssertEqual(
            CLIAuthProbe.parseCodex("Logged in using ChatGPT - t***@example.com"),
            ProviderAuth(loggedIn: true, email: nil, subscriptionType: nil, method: "ChatGPT", account: "t***@example.com")
        )
    }

    func testParseCodexAPIKeyWithoutAccount() {
        XCTAssertEqual(
            CLIAuthProbe.parseCodex("Logged in using an API key - sk-abc"),
            ProviderAuth(loggedIn: true, email: nil, subscriptionType: nil, method: "API key", account: nil)
        )
    }

    func testParseCodexNotLoggedIn() {
        XCTAssertEqual(
            CLIAuthProbe.parseCodex("Not logged in"),
            ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: nil, account: nil)
        )
    }

    func testParseClaudeLoggedIn() {
        XCTAssertEqual(
            CLIAuthProbe.parseClaude(Data(#"{"loggedIn":true,"authMethod":"claude.ai"}"#.utf8)),
            ProviderAuth(loggedIn: true, email: nil, subscriptionType: nil, method: "claude.ai", account: nil)
        )
    }

    func testParseClaudeEmptyDataIsNotLoggedIn() {
        XCTAssertEqual(
            CLIAuthProbe.parseClaude(Data()),
            ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: nil, account: nil)
        )
    }
}
