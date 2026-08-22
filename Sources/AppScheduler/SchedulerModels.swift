import Foundation

/// Usage state conclusion for an account.
public enum UsageState: Sendable {
    case sufficient
    case tight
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
