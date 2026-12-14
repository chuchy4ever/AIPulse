import Foundation

public enum LimitsPolicy {
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    public static func success(session: LimitWindow?, weekly: LimitWindow?, now: Date) -> LimitsState {
        let stamp = formatter.string(from: now)
        return LimitsState(session: session, weekly: weekly, fetchedAt: stamp, lastTryAt: stamp, stale: nil)
    }

    public static func failure(previous: LimitsState?, reason: LimitsStale, now: Date) -> LimitsState {
        LimitsState(
            session: previous?.session,
            weekly: previous?.weekly,
            fetchedAt: previous?.fetchedAt,
            lastTryAt: formatter.string(from: now),
            stale: reason
        )
    }
}
