import Foundation

/// 用量数据只有两个来源，**不再发起任何 HTTP 请求**：
///   1. 当前活跃账号：statusline 的零请求本地捕获（若新鲜，见 StatuslineUsageReader）。
///   2. 其余情况（非当前账号，或 statusline 暂时没有新鲜捕获）：本地缓存里的旧数据。
///
/// 早期实现在这两者之外还有一条 `GET /api/oauth/usage` 的真实请求兜底。删除原因：
/// 开发过程中频繁重建/重启这个 app，每次启动都会立刻触发一次这条兜底路径，
/// 短时间内攒出的请求量直接把 Anthropic 自己的接口打到 429（真机复现）。用户明确
/// 要求「不需要任何的请求，所有的 status 同步都是本地的」——非当前账号从此不再有
/// 实时数字，只能看到它最后一次是当前账号时留下的旧快照，直到你切到它、
/// Claude Code 自己产生新的 statusline 捕获为止。这是有意的取舍，不是半成品。
actor UsageService {
    private let cache: UsageCache
    private let inFlight: InFlight
    private let statuslineReader: StatuslineUsageReader
    private var _accountCredentials: AccountCredentials?

    func initialize(accountCredentials ac: AccountCredentials) {
        self._accountCredentials = ac
    }

    static func create(accountCredentials ac: AccountCredentials? = nil) async -> UsageService {
        let svc = UsageService()
        await svc.doLoad()
        if let ac = ac {
            await svc.initialize(accountCredentials: ac)
        }
        return svc
    }

    private init() {
        self.cache = UsageCache()
        self.inFlight = InFlight()
        self.statuslineReader = StatuslineUsageReader()
    }

    private func doLoad() {
        cache.load()
    }

    func fetchUsage(accountId: String) async -> UsageResult {
        if inFlight.isInFlight(accountId: accountId) {
            return cachedFallback(accountId: accountId)
        }

        guard inFlight.register(accountId: accountId) else {
            return cachedFallback(accountId: accountId)
        }
        defer { inFlight.unregister(accountId: accountId) }

        // 捕获必须晚于"活跃身份上一次换人"的时刻才认——否则切号后的第一次刷新会把
        // 上一个账号留在全局捕获文件里的数字记成新账号的，详见 StatuslineUsageReader。
        if let ac = _accountCredentials,
           await ac.currentId() == accountId,
           let snapshot = statuslineReader.readFresh(notBeforeMs: await ac.lastCredentialChangeAt()) {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            cache.write(accountId: accountId, snapshot: snapshot, fetchedAt: now)
            return UsageResult(accountId: accountId, snapshot: snapshot, fetchedAt: now, fresh: true, status: .ok)
        }

        return cachedFallback(accountId: accountId)
    }

    /// 账号被删除时清掉它的缓存条目。不清的话 `usage_cache.json` 会一直留着孤儿数据
    /// （真机上就攒下了一条已删账号的记录），删号再重新导入还可能撞回同一个 accountId、
    /// 直接读到上一辈子的用量数字。
    func forget(accountId: String) {
        cache.remove(accountId: accountId)
    }

    /// 启动时按账号库清理缓存：不在库里的条目一律丢弃，收拾掉历史遗留的孤儿。
    ///
    /// **账号库为空时一条都不删**：`readVaultFile` 有一条损坏分支会把 accounts.json
    /// 改名成 .corrupted 再返回空库，这时候拿"空"去对账等于把所有缓存清光——而非当前
    /// 账号的用量根本没有第二个来源（见 §5 已知限制），清掉就是永久丢失。空库本来也
    /// 没什么可对账的，跳过零成本。
    func pruneCache(keeping accountIds: [String]) {
        guard !accountIds.isEmpty else { return }
        let keep = Set(accountIds)
        for id in cache.accountIds() where !keep.contains(id) {
            cache.remove(accountId: id)
        }
    }

    func cachedSnapshot(for accountId: String) -> (snapshot: UsageSnapshot?, fetchedAt: Int64?) {
        let entry = cache.read(accountId: accountId)
        if let e = entry {
            return (e.snapshot, e.fetchedAt)
        }
        return (nil, nil)
    }

    // MARK: - Private

    private func cachedFallback(accountId: String) -> UsageResult {
        let entry = cache.read(accountId: accountId)
        if let e = entry {
            return UsageResult(
                accountId: accountId,
                snapshot: e.snapshot,
                fetchedAt: e.fetchedAt,
                fresh: false,
                status: .ok
            )
        }
        return UsageResult(
            accountId: accountId,
            snapshot: nil,
            fetchedAt: Int64(Date().timeIntervalSince1970 * 1000),
            fresh: false,
            status: .noData
        )
    }
}
