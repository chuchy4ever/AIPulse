import Foundation

public struct CollectorDependencies: Sendable {
    public var claudeDaily: @Sendable (_ since: String, _ prices: PriceTable) throws -> [DailyUsage]
    public var prices: @Sendable () async -> (PriceTable, ReportError?)
    public var limits: @Sendable (_ previous: LimitsState?) async -> LimitsState
    public var status: @Sendable (_ url: URL) async -> ServiceStatus?
    public var claudeAuth: @Sendable () async -> ProviderAuth
    public var claudeProfile: @Sendable () async -> ClaudeProfile?
    public var codexAuth: @Sendable () async -> ProviderAuth
    public var signOut: @Sendable () async -> Void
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
                try? KeychainCredentialStore().delete()
                let dataDirectory = CorePaths.tokenDeadMarker.deletingLastPathComponent()
                for name in [".signed-in-at", ".token-dead", ".token-alert"] {
                    try? FileManager.default.removeItem(at: dataDirectory.appendingPathComponent(name))
                }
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

public actor Collector {
    private let dependencies: CollectorDependencies
    private let store: ReportStore
    private let periods: Periods
    private let historyDays: Int
    private var cached: UsageReport?
    private var queue: Task<Void, Never>?
    private var collecting: Task<UsageReport, Never>?

    public init(dependencies: CollectorDependencies, store: ReportStore, periods: Periods, historyDays: Int = 120) {
        self.dependencies = dependencies
        self.store = store
        self.periods = periods
        self.historyDays = historyDays
    }

    public func collect() async -> UsageReport {
        if let running = collecting {
            return await running.value
        }
        let task = enqueue {
            let report = await self.gather()
            await self.finishCollect()
            return report
        }
        collecting = task
        return await task.value
    }

    public func refreshLimits() async -> UsageReport? {
        await enqueue {
            await self.refreshNow()
        }.value
    }

    public func signOut() async -> UsageReport {
        await enqueue {
            await self.dependencies.signOut()
            return await self.gather()
        }.value
    }

    public func latest() -> UsageReport? {
        cached ?? store.load()
    }

    private func enqueue<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> Task<T, Never> {
        let previous = queue
        let task = Task<T, Never> {
            _ = await previous?.value
            return await work()
        }
        queue = Task {
            _ = await task.value
        }
        return task
    }

    private func finishCollect() {
        collecting = nil
    }

    private func gather() async -> UsageReport {
        let now = dependencies.now()
        let today = periods.dayKey(now)
        let since = periods.dayKey(now.addingTimeInterval(-TimeInterval(historyDays) * 86_400))
        let previousLimits = latest()?.limits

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

        var claudeAuthState = await claudeAuth
        claudeAuthState.loggedIn = !(limits.stale == .authExpired || limits.stale == .noToken)
        claudeAuthState.method = "AIPulse"
        if claudeAuthState.loggedIn {
            let profile = await dependencies.claudeProfile()
            claudeAuthState.email = profile?.email ?? claudeAuthState.email
            claudeAuthState.subscriptionType = profile?.plan ?? claudeAuthState.subscriptionType
        } else {
            claudeAuthState.email = nil
            claudeAuthState.subscriptionType = nil
        }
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
        do {
            try store.save(report)
        } catch {
            report.errors.append(ReportError(source: "store", message: "\(error)"))
        }
        cached = report
        return report
    }

    private func refreshNow() async -> UsageReport? {
        guard var report = latest() else {
            return nil
        }
        report.limits = await dependencies.limits(report.limits)
        report.generatedAt = Self.timestamp(dependencies.now())
        do {
            try store.save(report)
        } catch {
            report.errors.append(ReportError(source: "store", message: "\(error)"))
        }
        cached = report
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
