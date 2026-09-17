import Foundation
import os.log

/// Main scheduler — ticks, manages backoff, classifies state, exposes refreshNow.
actor AppScheduler {
    private let backoffTracker: BackoffTracker
    private var _accountCredentials: AccountCredentials?
    private var _usageService: UsageService?
    private var tickTask: Task<Void, Never>?
    private var _mirror: StateClassifier.UsageMirror
    private var _usageStates: [String: UsageState] = [:]

    nonisolated let logger: Logger
    private let _activeContinuation: AsyncStream<ActiveState>.Continuation
    nonisolated let _activeStream: AsyncStream<ActiveState>

    private init() {
        self.backoffTracker = BackoffTracker()
        self._mirror = StateClassifier.UsageMirror()
        self.logger = Logger(subsystem: "com.cgy.claudeswapmenu", category: "scheduler")
        let pair = AsyncStream<ActiveState>.makeStream()
        self._activeContinuation = pair.continuation
        self._activeStream = pair.stream
    }

    func initialize(
        accountCredentials ac: AccountCredentials,
        usageService us: UsageService
    ) async {
        _accountCredentials = ac
        _usageService = us
        await us.initialize(accountCredentials: ac)
    }

    // MARK: - Start / Stop (T023)

    func start() {
        guard Config.autoRefreshEnabled else {
            logger.info("autoRefreshEnabled is false, not starting tick")
            return
        }
        guard tickTask == nil else { return }

        logger.info("starting scheduler tick loop, interval=\(Config.refreshIntervalSec)s")
        tickTask = Task { [weak self] in
            guard let self = self else { return }
            while !Task.isCancelled {
                await self.tick()
                do {
                    try await Task.sleep(nanoseconds: UInt64(Config.refreshIntervalSec) * 1_000_000_000)
                } catch {
                    break
                }
            }
        }
    }

    func stop() {
        tickTask?.cancel()
        tickTask = nil
        logger.info("tick loop stopped")
    }

    // MARK: - Tick (T020, T030, T031, T040)

    private func tick() async {
        guard let ac = _accountCredentials else { return }

        // 每个 tick 先做一次零请求的本地校正（`allowProbe: false`——README 承诺身份探针
        // 永远不按固定周期触发，这里绝不能放开）。目的有二：把 Claude Code 自己轮换过的
        // access_token 同步进 vault，别让我们存着一份已经作废的凭据等着下次切换时写回去；
        // 以及跟上用户直接在 Claude Code 里切到另一个已导入账号的情况。
        await ac.reconcileCurrentAccount(allowProbe: false)

        let accounts = await ac.listAccounts()
        guard !accounts.isEmpty else { return }
        let currentId = await ac.currentId()

        let allowedIds: [String] = accounts.compactMap { acct in
            self.backoffTracker.shouldRefresh(accountId: acct.accountId) ? acct.accountId : nil
        }

        guard !allowedIds.isEmpty else {
            logger.debug("all accounts in backoff")
            return
        }

        logger.info("tick: refreshing \(allowedIds.count)/\(accounts.count) accounts")

        let results: [UsageResult] = await withTaskGroup(of: UsageResult.self) { group in
            let us = _usageService
            for id in allowedIds {
                group.addTask {
                    if let us = us {
                        return await us.fetchUsage(accountId: id)
                    } else {
                        let now = Int64(Date().timeIntervalSince1970 * 1000)
                        return UsageResult(
                            accountId: id,
                            snapshot: nil,
                            fetchedAt: now,
                            fresh: false,
                            status: .noData
                        )
                    }
                }
            }
            var res: [UsageResult] = []
            for await result in group {
                res.append(result)
            }
            return res
        }

        for result in results {
            if let snapshot = result.snapshot {
                _mirror.set(result.accountId, snapshot: snapshot, fetchedAt: result.fetchedAt)
            }

            applyBackoff(for: result)
        }

        let classifier = StateClassifier()
        let accountIds = accounts.map { $0.accountId }
        _usageStates = classifier.classifyAll(accountIds: accountIds, mirror: _mirror)
        syncResetAlerts(accounts: accounts, classifier: classifier)

        let active = classifier.classifyActive(mirror: _mirror, currentId: currentId)
        _activeContinuation.yield(active)
        logger.info("activeState: \(active.rawValueStr)")
    }

    // MARK: - Manual Refresh (T041)

    func refreshNow() async {
        guard let ac = _accountCredentials else { return }
        let accounts = await ac.listAccounts()
        guard !accounts.isEmpty else { return }

        logger.info("manual refresh: \(accounts.count) accounts (ignoring backoff)")

        let results: [UsageResult] = await withTaskGroup(of: UsageResult.self) { group in
            let us = _usageService
            for acct in accounts {
                group.addTask {
                    if let us = us {
                        return await us.fetchUsage(accountId: acct.accountId)
                    } else {
                        let now = Int64(Date().timeIntervalSince1970 * 1000)
                        return UsageResult(
                            accountId: acct.accountId,
                            snapshot: nil,
                            fetchedAt: now,
                            fresh: false,
                            status: .noData
                        )
                    }
                }
            }
            var res: [UsageResult] = []
            for await result in group {
                res.append(result)
            }
            return res
        }

        for result in results {
            if let snapshot = result.snapshot {
                _mirror.set(result.accountId, snapshot: snapshot, fetchedAt: result.fetchedAt)
            }
            applyBackoff(for: result)
        }

        let classifier = StateClassifier()
        let accountIds = accounts.map { $0.accountId }
        _usageStates = classifier.classifyAll(accountIds: accountIds, mirror: _mirror)
        syncResetAlerts(accounts: accounts, classifier: classifier)

        let cid = await ac.currentId()
        let active = classifier.classifyActive(mirror: _mirror, currentId: cid)
        _activeContinuation.yield(active)
    }

    /// 把"哪些窗口该到点提醒"同步给系统（零请求：`fireAt` 全部来自已经拿到的 `resetsAt`）。
    /// 每次分类之后都跑一遍——identifier 是幂等的，重复调用不会堆积；
    /// 窗口翻篇之后旧的那条会因为不在期望集合里而被撤掉。
    private func syncResetAlerts(accounts: [Account], classifier: StateClassifier) {
        let inputs: [ResetAlertInput] = accounts.compactMap { account in
            guard let entry = _mirror.entry(account.accountId) else { return nil }
            return ResetAlertInput(
                accountId: account.accountId,
                displayLabel: account.displayLabel,
                snapshot: entry.snapshot,
                fetchedAt: entry.fetchedAt
            )
        }
        ResetNotifier.shared.sync(
            ResetAlertBuilder.alerts(for: inputs, classifier: classifier),
            hasInputs: !inputs.isEmpty
        )
    }

    // MARK: - Backoff bookkeeping

    enum BackoffOutcome {
        case success   // 本次实时查询成功
        case failure   // 真实失败（授权/网络/账号）
        case neutral   // 未真正发起请求（同账号去重复用缓存），不改动退避表
    }

    /// 判据是 `fresh`，不是「有没有快照」。
    ///
    /// 降级结果同样带旧快照，早期实现按「有快照即成功」记账，
    /// 只要有过一次缓存就永远清零退避（audit P0-2）。
    static func backoffOutcome(for result: UsageResult) -> BackoffOutcome {
        switch result.status {
        case .ok:
            return result.fresh ? .success : .neutral
        case .noData, .authFailed, .networkUnavailable, .accountNotFound:
            return .failure
        }
    }

    private func applyBackoff(for result: UsageResult) {
        switch Self.backoffOutcome(for: result) {
        case .success:
            backoffTracker.onSuccess(accountId: result.accountId)
        case .failure:
            backoffTracker.onFailure(accountId: result.accountId, reason: usageStatusReason(result.status))
        case .neutral:
            break
        }
    }

    // MARK: - State queries (contracts §1)

    func usageState(for accountId: String) -> UsageState {
        _usageStates[accountId] ?? .noData
    }

    func snapshot(for accountId: String) -> UsageSnapshot? {
        _mirror.snapshot(accountId)
    }

    /// 账号被删除：连带清掉内存里的快照镜像和状态结论，否则菜单重建时还会读到
    /// 已删账号的旧状态。
    func forget(accountId: String) {
        _mirror.remove(accountId)
        _usageStates.removeValue(forKey: accountId)
    }

    // MARK: - Config accessors (contracts §1)

    nonisolated static var autoRefreshEnabled: Bool {
        get { Config.autoRefreshEnabled }
        set { Config.autoRefreshEnabled = newValue }
    }

    nonisolated static var refreshIntervalSec: Int {
        get { Config.refreshIntervalSec }
        set { Config.refreshIntervalSec = newValue }
    }
}

// MARK: - Factory

extension AppScheduler {
    static func create() -> AppSchedulerFacade {
        let engine = AppScheduler()
        return AppSchedulerFacade(engine: engine, stream: engine._activeStream)
    }
}

// MARK: - Helpers

extension UsageState {
    var rawValueStr: String {
        switch self {
        case .sufficient: return "sufficient"
        case .tight: return "tight"
        case .limited: return "limited"
        case .noData: return "noData"
        }
    }
}

func usageStatusReason(_ status: UsageResultStatus) -> String {
    switch status {
    case .ok: return "ok"
    case .noData: return "noData"
    case .authFailed: return "authFailed"
    case .networkUnavailable: return "networkUnavailable"
    case .accountNotFound: return "accountNotFound"
    }
}
