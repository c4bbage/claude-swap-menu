import Foundation

/// Classifies usage snapshots into status conclusions.
///
/// Algorithm (data-model §4):
///   sufficient: snapshot valid AND shortWindow.usedPercent < threshold
///   tight: snapshot valid AND shortWindow.usedPercent >= threshold
///   noData: snapshot missing or no valid data
///
/// 量纲：usedPercent 与 threshold 同为 0–100（默认 80）。
final class StateClassifier: Sendable {
    /// Usage mirror: maps account ID to cached snapshot + fetchedAt.
    struct UsageMirror: Sendable {
        private var snapshots: [String: (snapshot: UsageSnapshot, fetchedAt: Int64)] = [:]

        func snapshot(_ accountId: String) -> UsageSnapshot? {
            snapshots[accountId]?.snapshot
        }

        mutating func set(_ accountId: String, snapshot: UsageSnapshot, fetchedAt: Int64) {
            snapshots[accountId] = (snapshot, fetchedAt)
        }

        func entry(_ accountId: String) -> (snapshot: UsageSnapshot, fetchedAt: Int64)? {
            snapshots[accountId]
        }
    }

    private let threshold: Double

    init(threshold: Double = Config.stateThreshold) {
        self.threshold = threshold
    }

    /// Classify a single account's usage state.
    ///
    /// 窗口已经过了自己的重置时间、但快照是重置前抓的（`isStalePastReset`）：
    /// 不再按这份过期百分比判 tight——新窗口早开始了，旧数字不能代表现在。
    /// 这一步让状态图标能在下一次 tick（默认 10 分钟一次，本身就是零请求的本地判断）
    /// 自动从"紧张"变回"正常"，不需要真的抓到新数据才会变，也不需要用户做任何操作。
    func classifyAccount(_ accountId: String, mirror: UsageMirror) -> UsageState {
        let entry = mirror.entry(accountId)
        guard let (snapshot, fetchedAt) = entry else { return .noData }
        if snapshot.shortWindow.isStalePastReset(fetchedAt: fetchedAt) {
            return .sufficient
        }
        if snapshot.shortWindow.usedPercent >= threshold {
            return .tight
        }
        return .sufficient
    }

    /// Classify the current (active) account's state for menu icon coloring.
    func classifyActive(mirror: UsageMirror, currentId: String?) -> ActiveState {
        guard let cid = currentId else { return .noData }
        return classifyAccount(cid, mirror: mirror)
    }

    /// Classify all accounts at once.
    func classifyAll(accountIds: [String], mirror: UsageMirror) -> [String: UsageState] {
        Dictionary(
            uniqueKeysWithValues: accountIds.map { id in (id, classifyAccount(id, mirror: mirror)) }
        )
    }
}
