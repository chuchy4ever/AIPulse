import Foundation

public struct LimitsService {
    private let keeper: TokenKeeper
    private let client: OAuthUsageClient
    private let now: @Sendable () -> Date

    public init(keeper: TokenKeeper, client: OAuthUsageClient, now: @escaping @Sendable () -> Date = { Date() }) {
        self.keeper = keeper
        self.client = client
        self.now = now
    }

    public func refresh(previous: LimitsState?) async -> LimitsState {
        switch await keeper.validAccessToken() {
        case .failure(let reason):
            return LimitsPolicy.failure(previous: previous, reason: reason, now: now())
        case .success(let token):
            do {
                let data = try await client.fetch(accessToken: token)
                let parsed = try LimitsParser.parse(data)
                return LimitsPolicy.success(session: parsed.session, weekly: parsed.weekly, now: now())
            } catch UsageFetchError.unauthorized {
                return LimitsPolicy.failure(previous: previous, reason: .authExpired, now: now())
            } catch {
                return LimitsPolicy.failure(previous: previous, reason: .failed, now: now())
            }
        }
    }
}
