import Foundation

public struct CollectorDependencies: Sendable {
    public var claudeDaily: @Sendable (_ since: String, _ prices: PriceTable) throws -> [DailyUsage]
    public var prices: @Sendable () async -> (PriceTable, ReportError?)
    public var limits: @Sendable (_ previous: LimitsState?) async -> LimitsState
    public var status: @Sendable (_ url: URL) async -> ServiceStatus?
    public var claudeAuth: @Sendable () async -> ProviderAuth
    public var claudeProfile: @Sendable () async -> ClaudeProfile?
    public var codexAuth: @Sendable () async -> ProviderAuth
    public var signOut: @Sendable () async -> Bool
    public var now: @Sendable () -> Date

    public static func live(timeZone: TimeZone = .current) -> CollectorDependencies {
        let pricingFile = CorePaths.pricingFile
        let scanner = ClaudeLogScanner(projectsDirectory: CorePaths.claudeProjectsDirectory, timeZone: timeZone)
        let usage = ClaudeUsageService(
            scanner: scanner,
            stateFile: pricingFile.deletingLastPathComponent().appendingPathComponent("scan-state-v1.json")
        )
        let keeper = TokenKeeper(
            store: KeychainCredentialStore(),
            client: OAuthTokenClient(),
            deadMarker: CorePaths.tokenDeadMarker
        )
        let limits = LimitsService(keeper: keeper, client: OAuthUsageClient())
        return CollectorDependencies(
            claudeDaily: { since, prices in
                try usage.daily(since: since, prices: prices)
            },
            prices: {
                await loadPrices(from: pricingFile)
            },
            limits: { previous in
                await limits.refresh(previous: previous)
            },
            status: { url in
                await StatusPageClient().fetch(url)
            },
            claudeAuth: {
                await CLIAuthProbe().claude()
            },
            claudeProfile: {
                guard case .success(let token) = await keeper.validAccessToken() else { return nil }
                return await OAuthProfileClient().fetch(accessToken: token)
            },
            codexAuth: {
                await CLIAuthProbe().codex()
            },
            signOut: {
                await keeper.forget()
                do {
                    try KeychainCredentialStore().delete()
                } catch {
                    return false
                }
                let dataDirectory = CorePaths.tokenDeadMarker.deletingLastPathComponent()
                for name in [".signed-in-at", ".token-dead", ".token-alert"] {
                    try? FileManager.default.removeItem(at: dataDirectory.appendingPathComponent(name))
                }
                return true
            },
            now: {
                Date()
            }
        )
    }

    private static func loadPrices(from file: URL) async -> (PriceTable, ReportError?) {
        var failure: ReportError?
        if isStale(file) {
            do {
                try await PricingStore.download(to: file)
            } catch {
                failure = ReportError(source: "pricing", message: "\(error)")
            }
        }
        return (PricingStore.load(from: file), failure)
    }

    private static func isStale(_ file: URL) -> Bool {
        guard
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
            let modified = attributes[.modificationDate] as? Date
        else {
            return true
        }
        return Date().timeIntervalSince(modified) > 86_400
    }
}

private final class DeadlineRace<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?

    init(_ continuation: CheckedContinuation<Value?, Never>) {
        self.continuation = continuation
    }

    func finish(_ value: Value?) {
        let pending = lock.withLock { () -> CheckedContinuation<Value?, Never>? in
            let current = continuation
            continuation = nil
            return current
        }
        pending?.resume(returning: value)
    }
}

public actor Collector {
    private let dependencies: CollectorDependencies
    private let store: ReportStore
    private let periods: Periods
    private let historyDays: Int
    private let stepDeadline: Duration
    private var cached: UsageReport?
    private var queue: Task<Void, Never>?
    private var collecting: (id: UUID, task: Task<UsageReport, Never>)?
    private var profile: (value: ClaudeProfile, fetchedAt: Date)?
    private var generation = 0

    public init(
        dependencies: CollectorDependencies,
        store: ReportStore,
        periods: Periods,
        historyDays: Int = 120,
        stepDeadline: Duration = .seconds(120)
    ) {
        self.dependencies = dependencies
        self.store = store
        self.periods = periods
        self.historyDays = historyDays
        self.stepDeadline = stepDeadline
    }

    public func collect() async -> UsageReport {
        if let running = collecting {
            if let report = await Self.wait(for: running.task, atMost: stepDeadline) {
                return report
            }
            collecting = nil
        }
        let id = UUID()
        let task = enqueue {
            let report = await self.gather()
            await self.finishCollect(id)
            return report
        }
        collecting = (id, task)
        return await task.value
    }

    public func refreshLimits() async -> UsageReport? {
        await enqueue {
            await self.refreshNow()
        }.value
    }

    public func signOut() async -> (report: UsageReport, removed: Bool) {
        await enqueue {
            await self.performSignOut()
        }.value
    }

    public func latest() -> UsageReport? {
        cached ?? store.load()
    }

    private static func wait<T: Sendable>(for task: Task<T, Never>, atMost deadline: Duration) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let race = DeadlineRace(continuation)
            Task {
                race.finish(await task.value)
            }
            Task {
                try? await Task.sleep(for: deadline)
                race.finish(nil)
            }
        }
    }

    private func enqueue<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> Task<T, Never> {
        let previous = queue
        let deadline = stepDeadline
        let task = Task<T, Never> {
            if let previous {
                _ = await Self.wait(for: previous, atMost: deadline)
            }
            return await work()
        }
        queue = Task {
            _ = await task.value
        }
        return task
    }

    private func finishCollect(_ id: UUID) {
        if collecting?.id == id {
            collecting = nil
        }
    }

    private func performSignOut() async -> (report: UsageReport, removed: Bool) {
        let removed = await dependencies.signOut()
        if removed {
            profile = nil
        }
        let report = await gather()
        return (report, removed)
    }

    private func gather() async -> UsageReport {
        generation += 1
        let mine = generation
        let now = dependencies.now()
        let today = periods.dayKey(now)
        let since = periods.dayKey(now.addingTimeInterval(-TimeInterval(historyDays) * 86_400))
        let previousLimits = latest()?.limits
        let previousClaudeAuth = latest()?.auth["claude"]

        async let pricing = dependencies.prices()
        async let limitsState = dependencies.limits(previousLimits)
        async let anthropicStatus = dependencies.status(StatusPageClient.anthropic)
        async let openaiStatus = dependencies.status(StatusPageClient.openai)
        async let claudeAuth = dependencies.claudeAuth()
        async let codexAuth = dependencies.codexAuth()

        var errors: [ReportError] = []
        let (prices, pricesError) = await pricing
        if let pricesError {
            errors.append(pricesError)
        }

        let daily: [DailyUsage]
        do {
            daily = try await dailyUsage(since: since, prices: prices)
        } catch {
            errors.append(ReportError(source: "claude", message: "\(error)"))
            daily = []
        }

        let limits = await limitsState
        var services: [String: ServiceStatus] = [:]
        if let status = await anthropicStatus {
            services["anthropic"] = status
        } else {
            errors.append(ReportError(source: "status.anthropic", message: "unavailable"))
        }
        if let status = await openaiStatus {
            services["openai"] = status
        } else {
            errors.append(ReportError(source: "status.openai", message: "unavailable"))
        }

        let baseClaudeAuth = await claudeAuth
        let claudeAuthState = await self.claudeAuth(base: baseClaudeAuth, limits: limits, previous: previousClaudeAuth)
        let codexAuthState = await codexAuth
        var report = UsageReport(
            schemaVersion: UsageReport.schemaVersion,
            generatedAt: Self.timestamp(now),
            claude: UsageAggregator.provider(
                daily: daily,
                today: today,
                weeklyResetsAt: limits.weekly?.resetsAt,
                periods: periods
            ),
            codex: nil,
            limits: limits,
            services: services,
            auth: ["claude": claudeAuthState, "codex": codexAuthState],
            errors: errors
        )
        if mine == generation {
            do {
                try store.save(report)
            } catch {
                report.errors.append(ReportError(source: "store", message: "\(error)"))
            }
            cached = report
        }
        return report
    }

    private func claudeAuth(base: ProviderAuth, limits: LimitsState, previous: ProviderAuth?) async -> ProviderAuth {
        var auth = base
        auth.loggedIn = !(limits.stale == .authExpired || limits.stale == .noToken)
        auth.method = "AIPulse"
        guard auth.loggedIn else {
            profile = nil
            auth.email = nil
            auth.subscriptionType = nil
            return auth
        }
        let now = dependencies.now()
        let fresh = profile.map { now.timeIntervalSince($0.fetchedAt) <= 86_400 } ?? false
        if !fresh || previous?.loggedIn != true {
            if let fetched = await dependencies.claudeProfile() {
                profile = (fetched, now)
            }
        }
        let previousLoggedIn = previous?.loggedIn == true
        auth.email = profile?.value.email ?? (previousLoggedIn ? previous?.email : nil)
        auth.subscriptionType = profile?.value.plan ?? (previousLoggedIn ? previous?.subscriptionType : nil)
        return auth
    }

    private func refreshNow() async -> UsageReport? {
        generation += 1
        let mine = generation
        guard var report = latest() else {
            return nil
        }
        let limits = await dependencies.limits(report.limits)
        report.limits = limits
        report.auth["claude"] = await claudeAuth(
            base: report.auth["claude"] ?? ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: nil, account: nil),
            limits: limits,
            previous: report.auth["claude"]
        )
        report.generatedAt = Self.timestamp(dependencies.now())
        if mine == generation {
            do {
                try store.save(report)
            } catch {
                report.errors.append(ReportError(source: "store", message: "\(error)"))
            }
            cached = report
        }
        return report
    }

    private func dailyUsage(since: String, prices: PriceTable) async throws -> [DailyUsage] {
        let claudeDaily = dependencies.claudeDaily
        return try await Task.detached(priority: .utility) {
            try claudeDaily(since, prices)
        }.value
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
