import Foundation

/// Per-account backoff tracker. In-memory only — not persisted across launches.
///
/// Algorithm (data-model §5):
///   onFailure: consecutiveFailures += 1; nextAllowedAt = now + min(base * 2^count, cap)
///   onSuccess: reset to 0 failures, nextAllowedAt = now (immediately allowed)
///   shouldRefresh: entry == nil or now >= nextAllowedAt
final class BackoffTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: BackoffEntry] = [:]

    /// Record a failure for an account. Computes next allowed time with exponential backoff.
    func onFailure(accountId: String, reason: String = "unknown") {
        lock.lock()
        defer { lock.unlock() }

        let nowMs = now()
        var entry = entries[accountId] ?? BackoffEntry(accountId: accountId)
        entry.consecutiveFailures += 1
        let delaySec = Self.delaySeconds(
            failures: entry.consecutiveFailures,
            base: Config.backoffBaseSec,
            cap: Config.backoffCapSec
        )
        entry.nextAllowedAt = nowMs + Int64(delaySec * 1000)
        entry.lastResult = .failure(reason)
        entries[accountId] = entry
    }

    /// Record a success for an account. Resets backoff to normal.
    func onSuccess(accountId: String) {
        lock.lock()
        defer { lock.unlock() }

        let nowMs = now()
        entries[accountId] = BackoffEntry(
            accountId: accountId,
            consecutiveFailures: 0,
            nextAllowedAt: nowMs,
            lastResult: .success
        )
    }

    /// Returns true if the account is allowed to refresh now.
    func shouldRefresh(accountId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let nowMs = now()
        guard let entry = entries[accountId] else { return true }
        return nowMs >= entry.nextAllowedAt
    }

    /// Get current backoff entry for debugging.
    func entry(for accountId: String) -> BackoffEntry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[accountId]
    }

    /// Get consecutive failure count for an account.
    func consecutiveFailures(for accountId: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries[accountId]?.consecutiveFailures ?? 0
    }

    /// Reset all backoff entries (e.g., on app startup).
    func resetAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
    }

    /// delay = min(base * 2^failures, cap)
    ///
    /// 先封顶移位再乘，避免 `base * (1 << failures)` 在长期失败（约 54 次连续失败，
    /// cap=1800s 时约 27 小时）时整数溢出并 trap（audit P1-5）。
    static func delaySeconds(failures: Int, base: Int, cap: Int) -> Int {
        guard failures > 0, base > 0 else { return max(0, min(base, cap)) }
        // base * 2^shift 一旦 >= cap 就无需继续放大，31 位足够覆盖任何合理 cap
        let shift = min(failures, 31)
        let multiplier = 1 << shift
        let (product, overflow) = base.multipliedReportingOverflow(by: multiplier)
        if overflow { return cap }
        return min(product, cap)
    }

    private func now() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
