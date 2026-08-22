import Foundation

/// Window data for a usage period (5h short or 7d long).
///
/// 量纲口径（与官方 statusline `rate_limits.*` 一致，见 usage-service/data-model.md §3）：
///   - usedPercent: 0–100（**不是** 0..1）
///   - resetsAt:    Unix epoch **秒**（不是毫秒）
public struct Window: Codable, Sendable {
    /// 已用百分比，0–100
    public let usedPercent: Double
    public let used: Double?
    public let limit: Double?
    /// 窗口重置时刻，Unix epoch 秒
    public let resetsAt: Int64?

    public init(
        usedPercent: Double,
        used: Double? = nil,
        limit: Double? = nil,
        resetsAt: Int64? = nil
    ) {
        self.usedPercent = usedPercent
        self.used = used
        self.limit = limit
        self.resetsAt = resetsAt
    }

    /// `usedPercent` 是不是已知过期到跨过了这条窗口自己的重置时刻。
    ///
    /// `resetsAt` 之前只用来算倒计时文案显示，从没被当过判断依据——真机反馈问到
    /// "五个小时后界面会自动显示重置后的结论吗"，答案本来是不会：拿到这份快照的时刻
    /// （`fetchedAt`）如果早于 `resetsAt`，这个 `usedPercent` 描述的就是**上一个窗口**，
    /// 新窗口早就开始了，只是我们还没抓到新数据——但没人去检查这件事，旧数字（可能还是
    /// 三位数的超额值）会一直显示到下次真的抓到新数据为止，哪怕已经过了重置时间很久。
    ///
    /// 只说"这个数字已知不能代表现在"，不代表新窗口一定是 0——我们真不知道重置后
    /// 用了多少，不去编。调用方看到 `true` 时应该改成"已重置、等新数据"这类明确文案，
    /// 而不是继续显示这个百分比，也不是自己编一个 0% 出来。
    public func isStalePastReset(fetchedAt: Int64, now: Date = Date()) -> Bool {
        guard let resetsAt = resetsAt else { return false }
        let resetsAtMs = resetsAt * 1000
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return nowMs >= resetsAtMs && fetchedAt < resetsAtMs
    }
}

/// Usage snapshot for a single account.
public struct UsageSnapshot: Codable, Sendable {
    public let tier: String?
    public let shortWindow: Window
    /// 7d 窗口；接口未返回时为 nil（FR 容错，见 task T020「窗口缺失容错」）
    public let longWindow: Window?

    public init(
        tier: String?,
        shortWindow: Window,
        longWindow: Window?
    ) {
        self.tier = tier
        self.shortWindow = shortWindow
        self.longWindow = longWindow
    }
}

/// Result of a usage query.
public struct UsageResult: Sendable {
    public let accountId: String
    public let snapshot: UsageSnapshot?
    public let fetchedAt: Int64
    public let fresh: Bool
    public let status: UsageResultStatus

    public init(
        accountId: String,
        snapshot: UsageSnapshot?,
        fetchedAt: Int64,
        fresh: Bool,
        status: UsageResultStatus
    ) {
        self.accountId = accountId
        self.snapshot = snapshot
        self.fetchedAt = fetchedAt
        self.fresh = fresh
        self.status = status
    }
}

/// Status of a usage result.
public enum UsageResultStatus: Sendable {
    case ok
    case noData
    case authFailed
    case networkUnavailable
    case accountNotFound

    public var isFailure: Bool {
        switch self {
        case .ok: return false
        case .noData, .authFailed, .networkUnavailable, .accountNotFound: return true
        }
    }
}

/// Per-account cache entry.
struct CacheEntry: Codable, Sendable {
    let snapshot: UsageSnapshot
    let fetchedAt: Int64
    let sourceFresh: Bool
}

/// Top-level on-disk cache structure.
struct UsageCacheFile: Codable, Sendable {
    var version: Int
    var entries: [String: CacheEntry]

    static let empty = UsageCacheFile(version: 1, entries: [:])
}
