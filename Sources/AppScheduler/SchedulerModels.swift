import Foundation

/// Usage state conclusion for an account.
///
/// `limited` 是独立的一档，不是"更红的 tight"：窗口已经打满（usedPercent >= 100），
/// 这个账号现在发不出任何请求，得等重置或者换账号，跟"用得比较多但还能用"是两件事。
/// 加这一档的直接原因是真机现场：周额度打满（7d 100%）的同时 5h 窗口只用了 11%，
/// 而旧实现只看 5h，把这个账号判成 `sufficient`（绿勾），跟 Claude Code 终端里
/// "You've hit your weekly limit" 正面矛盾——用户在菜单栏上完全看不出自己已经被限流。
public enum UsageState: Sendable {
    case sufficient
    case tight
    case limited
    case noData
}

/// Active state — current account's usage state for menu icon coloring.
public typealias ActiveState = UsageState

/// Per-account backoff entry (in-memory, not persisted).
struct BackoffEntry: Sendable {
    let accountId: String
    var consecutiveFailures: Int
    var nextAllowedAt: Int64
    var lastResult: ResultType?

    init(
        accountId: String,
        consecutiveFailures: Int = 0,
        nextAllowedAt: Int64 = 0,
        lastResult: ResultType? = nil
    ) {
        self.accountId = accountId
        self.consecutiveFailures = consecutiveFailures
        self.nextAllowedAt = nextAllowedAt
        self.lastResult = lastResult
    }
}

enum ResultType: Sendable {
    case success
    case failure(String)
}
