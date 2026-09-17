import Foundation

/// Classifies usage snapshots into status conclusions.
///
/// Algorithm：**两个窗口分别判，取更坏的那个**。
///   limited:    该窗口 usedPercent >= 100（额度打满，现在发不出请求）
///   tight:      该窗口 usedPercent >= threshold（默认 80）
///   sufficient: 以上都不满足
///   noData:     快照缺失
///
/// 早期实现只看 `shortWindow`，`longWindow` 从头到尾没参与过任何判断——真机现场
/// 7d 打到 100%（Claude Code 已经在报 "You've hit your weekly limit"）、5h 才用了
/// 11%，于是账号被判成 `sufficient`，菜单栏一路绿勾。7d 是独立的一条限流轴，
/// 打满了照样谁都动不了，不能因为 5h 宽裕就说这个账号可用。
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

        mutating func remove(_ accountId: String) {
            snapshots.removeValue(forKey: accountId)
        }
    }

    private let threshold: Double

    /// 打满判据。用 `>= 100` 而不是"接近 100"：这个数字是官方 statusline 直接给的
    /// 已用百分比，打满时就是整 100（真机 usage_cache.json 实测），不去猜 99.x
    /// 到底算不算满——猜错的方向是把还能用的账号报成不可用，比漏报更烦人。
    static let limitedPercent: Double = 100.0

    init(threshold: Double = Config.stateThreshold) {
        self.threshold = threshold
    }

    /// 单个窗口的结论 + 它是哪个窗口。
    ///
    /// UI 需要的不只是"最终什么状态"，还有"该显示哪一个数字"：7d 打满而 5h 只用了
    /// 11% 时，状态栏继续显示 11% 属于误导——得显示那个真正卡住你的窗口。
    struct WindowVerdict: Sendable {
        let label: String
        let window: Window
        let state: UsageState
        /// 这份百分比已知跨过了自己的重置时刻：结论按"已重置"算，但数字不能再拿来显示。
        let isStale: Bool
    }

    /// 严重程度序，用来在两个窗口之间取更坏的那个。
    static func severity(_ state: UsageState) -> Int {
        switch state {
        case .noData: return -1
        case .sufficient: return 0
        case .tight: return 1
        case .limited: return 2
        }
    }

    /// 判一个窗口。`isStalePastReset` 命中时结论是 `sufficient`（新窗口早开始了，
    /// 旧百分比不能代表现在），但只对这一个窗口成立——另一个窗口该是什么还是什么。
    /// 旧实现在这里直接 `return .sufficient` 结束整个账号的判定，等于 5h 一跨过重置
    /// 就顺手把 7d 打满的事实一起抹掉了。
    func verdict(for window: Window, label: String, fetchedAt: Int64, now: Date = Date()) -> WindowVerdict {
        if window.isStalePastReset(fetchedAt: fetchedAt, now: now) {
            return WindowVerdict(label: label, window: window, state: .sufficient, isStale: true)
        }
        let state: UsageState
        if window.usedPercent >= Self.limitedPercent {
            state = .limited
        } else if window.usedPercent >= threshold {
            state = .tight
        } else {
            state = .sufficient
        }
        return WindowVerdict(label: label, window: window, state: state, isStale: false)
    }

    func verdicts(snapshot: UsageSnapshot, fetchedAt: Int64, now: Date = Date()) -> [WindowVerdict] {
        var out = [verdict(for: snapshot.shortWindow, label: "5h", fetchedAt: fetchedAt, now: now)]
        if let long = snapshot.longWindow {
            out.append(verdict(for: long, label: "7d", fetchedAt: fetchedAt, now: now))
        }
        return out
    }

    /// 决定账号状态、也决定 UI 该显示哪个窗口的那一条：取最坏的窗口，
    /// 并列时保留 5h（重置更近、历来就是状态栏显示的那个数字，不无谓改变默认行为）。
    func governing(snapshot: UsageSnapshot, fetchedAt: Int64, now: Date = Date()) -> WindowVerdict? {
        verdicts(snapshot: snapshot, fetchedAt: fetchedAt, now: now)
            .max(by: { Self.severity($0.state) < Self.severity($1.state) })
    }

    /// Classify a single account's usage state：两个窗口都判，取更坏的那个。
    ///
    /// 窗口已经过了自己的重置时间、但快照是重置前抓的（`isStalePastReset`）：
    /// 那**一个窗口**不再按过期百分比判 tight/limited——新窗口早开始了，旧数字不能
    /// 代表现在。这一步让状态图标能在下一次 tick（默认 10 分钟一次，本身就是零请求的
    /// 本地判断）自动从"紧张"变回"正常"，不需要真的抓到新数据才会变，也不需要用户
    /// 做任何操作。注意它只赦免跨过重置的那个窗口：5h 重置了不代表 7d 也重置了。
    func classifyAccount(_ accountId: String, mirror: UsageMirror, now: Date = Date()) -> UsageState {
        guard let (snapshot, fetchedAt) = mirror.entry(accountId) else { return .noData }
        return governing(snapshot: snapshot, fetchedAt: fetchedAt, now: now)?.state ?? .noData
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
