import Foundation
import Testing
@testable import claude_swap_menu

/// `Window.isStalePastReset`：窗口是否已知过期到跨过了自己的重置时刻。
///
/// 真机反馈问到"五个小时后界面会自动显示重置后的结论吗"——修复前的答案是不会：
/// `resetsAt` 只用来算倒计时文案，从没被当过判断依据，旧的 usedPercent 会一直显示
/// 到真的抓到新数据为止，哪怕早就过了重置时间。
struct WindowStalenessTests {

    private func window(resetsAt: Int64?) -> Window {
        Window(usedPercent: 108, resetsAt: resetsAt)
    }

    @Test func staleWhenResetHasPassedAndSnapshotPredatesIt() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let w = window(resetsAt: 1_999_000) // 重置时刻早于 now
        let fetchedAtMs = Int64(1_998_000 * 1000) // 抓取时刻早于重置时刻
        #expect(w.isStalePastReset(fetchedAt: fetchedAtMs, now: now))
    }

    @Test func notStaleWhenResetHasNotHappenedYet() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let w = window(resetsAt: 2_000_000) // 重置时刻还没到
        let fetchedAtMs = Int64(999_000 * 1000)
        #expect(!w.isStalePastReset(fetchedAt: fetchedAtMs, now: now))
    }

    /// 重置已经过了，但这份快照是重置**之后**才抓的——已经是新窗口的真实数据，不算过期。
    @Test func notStaleWhenSnapshotWasFetchedAfterReset() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let w = window(resetsAt: 1_999_000)
        let fetchedAtMs = Int64(1_999_500 * 1000) // 抓取时刻晚于重置时刻
        #expect(!w.isStalePastReset(fetchedAt: fetchedAtMs, now: now))
    }

    @Test func notStaleWhenNoResetsAtKnown() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let w = window(resetsAt: nil)
        #expect(!w.isStalePastReset(fetchedAt: 0, now: now))
    }

    @Test func exactlyAtResetBoundaryCountsAsStale() {
        let now = Date(timeIntervalSince1970: 1_999_000)
        let w = window(resetsAt: 1_999_000)
        let fetchedAtMs = Int64(1_998_000 * 1000)
        #expect(w.isStalePastReset(fetchedAt: fetchedAtMs, now: now))
    }
}
