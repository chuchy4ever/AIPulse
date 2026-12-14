import Foundation

public actor TokenKeeper {
    private struct Snapshot {
        let credentials: OAuthCredentials?
        let decision: TokenDecision
    }

    private let store: CredentialStore
    private let client: OAuthTokenClient
    private let deadMarker: URL
    private let now: @Sendable () -> Date
    private var refreshTask: Task<Result<String, LimitsStale>, Never>?
    private var pending: OAuthCredentials?

    public init(store: CredentialStore, client: OAuthTokenClient, deadMarker: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.client = client
        self.deadMarker = deadMarker
        self.now = now
    }

    public func forget() {
        pending = nil
    }

    public func validAccessToken() async -> Result<String, LimitsStale> {
        guard let snapshot = snapshot() else { return .failure(.failed) }
        if let result = immediate(snapshot) {
            return result
        }
        if let task = refreshTask {
            return await task.value
        }
        let task = Task { await self.refreshOnce() }
        refreshTask = task
        let result = await task.value
        refreshTask = nil
        return result
    }

    private func refreshOnce() async -> Result<String, LimitsStale> {
        guard let snapshot = snapshot() else { return .failure(.failed) }
        if let result = immediate(snapshot) {
            return result
        }
        guard let old = snapshot.credentials, let refreshToken = old.refreshToken else {
            return .failure(.authExpired)
        }
        switch await client.refresh(refreshToken: refreshToken) {
        case .refreshed(let response):
            let updated = TokenPolicy.merged(old, with: response, now: now())
            pending = updated
            do {
                try store.save(updated)
                pending = nil
            } catch {}
            return .success(updated.accessToken)
        case .rejected:
            try? AtomicWrite.write(Data(TokenPolicy.fingerprint(refreshToken).utf8), to: deadMarker)
            return .failure(.authExpired)
        case .failed:
            return .failure(.failed)
        }
    }

    private func snapshot() -> Snapshot? {
        do {
            if let pending, (try? store.save(pending)) != nil {
                self.pending = nil
            }
            let credentials = try self.pending ?? store.load()
            let decision = TokenPolicy.decide(credentials, now: now(), deadFingerprint: deadFingerprint())
            return Snapshot(credentials: credentials, decision: decision)
        } catch {
            return nil
        }
    }

    private func immediate(_ snapshot: Snapshot) -> Result<String, LimitsStale>? {
        switch snapshot.decision {
        case .valid:
            return .success(snapshot.credentials?.accessToken ?? "")
        case .noCredentials:
            return .failure(.noToken)
        case .noRefreshToken, .dead:
            return .failure(.authExpired)
        case .refresh:
            return nil
        }
    }

    private func deadFingerprint() -> String? {
        guard let text = try? String(contentsOf: deadMarker, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
