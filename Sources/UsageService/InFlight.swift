import Foundation

/// 同账号并发去重表：accountId → 是否有进行中的查询。
///
/// 仅由 `UsageService`（actor）持有并访问，故无需额外加锁。
final class InFlight {
    private var _active: Set<String> = []

    /// 登记一次查询。已有进行中的同账号查询时返回 false。
    @discardableResult
    func register(accountId: String) -> Bool {
        _active.insert(accountId).inserted
    }

    func isInFlight(accountId: String) -> Bool {
        _active.contains(accountId)
    }

    func unregister(accountId: String) {
        _active.remove(accountId)
    }
}
