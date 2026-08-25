import Foundation

/// Public facade for AppScheduler — provides nonisolated async stream and delegates to actor.
public final class AppSchedulerFacade: @unchecked Sendable {
    private let _engine: AppScheduler
    public let activeState: AsyncStream<ActiveState>

    init(engine: AppScheduler, stream: AsyncStream<ActiveState>) {
        self._engine = engine
        self.activeState = stream
    }

    public func refreshNow() async {
        await _engine.refreshNow()
    }

    public func usageState(for accountId: String) async -> UsageState {
        await _engine.usageState(for: accountId)
    }

    public func snapshot(for accountId: String) async -> UsageSnapshot? {
        await _engine.snapshot(for: accountId)
    }

    public func forget(accountId: String) async {
        await _engine.forget(accountId: accountId)
    }

    func initialize(
        accountCredentials ac: AccountCredentials,
        usageService us: UsageService
    ) async {
        await _engine.initialize(accountCredentials: ac, usageService: us)
    }

    public func start() async {
        await _engine.start()
    }

    public func stop() async {
        await _engine.stop()
    }
}
