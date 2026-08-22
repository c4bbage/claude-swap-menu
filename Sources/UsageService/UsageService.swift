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

        if let ac = _accountCredentials,
           await ac.currentId() == accountId,
           let snapshot = statuslineReader.readFresh() {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            cache.write(accountId: accountId, snapshot: snapshot, fetchedAt: now)
            return UsageResult(accountId: accountId, snapshot: snapshot, fetchedAt: now, fresh: true, status: .ok)
        }

        return cachedFallback(accountId: accountId)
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
