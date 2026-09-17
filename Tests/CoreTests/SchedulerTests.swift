import Foundation
import Testing
@testable import claude_swap_menu

/// 退避算法（app-scheduler/data-model.md §5）：delay = min(base * 2^failures, cap)
struct BackoffTests {

    @Test func delayGrowsExponentially() {
        #expect(BackoffTracker.delaySeconds(failures: 1, base: 600, cap: 1_000_000) == 1_200)
        #expect(BackoffTracker.delaySeconds(failures: 2, base: 600, cap: 1_000_000) == 2_400)
        #expect(BackoffTracker.delaySeconds(failures: 3, base: 600, cap: 1_000_000) == 4_800)
    }

    @Test func delayIsCapped() {
        #expect(BackoffTracker.delaySeconds(failures: 5, base: 600, cap: 1_800) == 1_800)
        #expect(BackoffTracker.delaySeconds(failures: 50, base: 600, cap: 1_800) == 1_800)
    }

    /// 早期实现是 `base * (1 << failures)`，min 在乘法之后：
    /// 约 54 次连续失败（cap=1800s 时约 27 小时）会整数溢出并 trap。
    @Test func survivesLongFailureStreaksWithoutOverflow() {
        for failures in [53, 54, 63, 64, 128, 10_000] {
            #expect(BackoffTracker.delaySeconds(failures: failures, base: 600, cap: 1_800) == 1_800)
        }
    }

    @Test func trackerBlocksThenRecovers() {
        let tracker = BackoffTracker()
        #expect(tracker.shouldRefresh(accountId: "a"))

        tracker.onFailure(accountId: "a")
        #expect(!tracker.shouldRefresh(accountId: "a"))
        #expect(tracker.consecutiveFailures(for: "a") == 1)

        tracker.onSuccess(accountId: "a")
        #expect(tracker.shouldRefresh(accountId: "a"))
        #expect(tracker.consecutiveFailures(for: "a") == 0)
    }
}

/// 失败记账口径。回归护栏：降级结果带旧快照，不能因此被记成成功。
struct BackoffOutcomeTests {

    private func result(status: UsageResultStatus, fresh: Bool, hasSnapshot: Bool) -> UsageResult {
        let window = Window(usedPercent: 10)
        return UsageResult(
            accountId: "a",
            snapshot: hasSnapshot ? UsageSnapshot(tier: nil, shortWindow: window, longWindow: nil) : nil,
            fetchedAt: 0,
            fresh: fresh,
            status: status
        )
    }

    @Test func freshOkIsSuccess() {
        #expect(AppScheduler.backoffOutcome(
            for: result(status: .ok, fresh: true, hasSnapshot: true)
        ) == .success)
    }

    /// audit P0-2：401 但本地有缓存时，早期实现返回 .ok + 旧快照，
    /// 调度器按「有快照即成功」记账，退避永不生效。
    @Test func staleSnapshotAfterAuthFailureIsFailure() {
        #expect(AppScheduler.backoffOutcome(
            for: result(status: .authFailed, fresh: false, hasSnapshot: true)
        ) == .failure)
    }

    @Test func offlineWithCacheIsFailure() {
        #expect(AppScheduler.backoffOutcome(
            for: result(status: .networkUnavailable, fresh: false, hasSnapshot: true)
        ) == .failure)
    }

    /// 同账号去重复用缓存并没有真的发请求，不该改动退避表。
    @Test func dedupedCacheHitIsNeutral() {
        #expect(AppScheduler.backoffOutcome(
            for: result(status: .ok, fresh: false, hasSnapshot: true)
        ) == .neutral)
    }

    @Test func noDataIsFailure() {
        #expect(AppScheduler.backoffOutcome(
            for: result(status: .noData, fresh: false, hasSnapshot: false)
        ) == .failure)
    }
}

/// 状态归纳（app-scheduler/data-model.md §4），阈值与 usedPercent 同为 0–100。
struct StateClassifierTests {

    private func mirror(percent: Double) -> StateClassifier.UsageMirror {
        var m = StateClassifier.UsageMirror()
        m.set("a", snapshot: UsageSnapshot(
            tier: nil,
            shortWindow: Window(usedPercent: percent),
            longWindow: nil
        ), fetchedAt: 0)
        return m
    }

    @Test func belowThresholdIsSufficient() {
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("a", mirror: mirror(percent: 79.9)) == .sufficient)
    }

    @Test func atOrAboveThresholdIsTight() {
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("a", mirror: mirror(percent: 80)) == .tight)
        #expect(c.classifyAccount("a", mirror: mirror(percent: 95)) == .tight)
    }

    /// 阈值曾按 0..1 写成 0.8，配 0–100 的 usedPercent 等于「用超 0.8% 就报红」。
    @Test func lowUsageIsNotTightUnderCorrectScale() {
        let c = StateClassifier(threshold: Config.stateThreshold)
        #expect(Config.stateThreshold == 80.0)
        #expect(c.classifyAccount("a", mirror: mirror(percent: 5)) == .sufficient)
    }

    @Test func missingSnapshotIsNoData() {
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("missing", mirror: mirror(percent: 10)) == .noData)
        #expect(c.classifyActive(mirror: mirror(percent: 10), currentId: nil) == .noData)
    }

    /// 窗口已经过了自己的重置时间、但快照是重置前抓的：不再按这份过期百分比判 tight——
    /// 状态图标应该在下一次 tick（零请求的本地判断）自动从紧张变回正常，不需要真的
    /// 抓到新数据（真机反馈问到"五个小时后会自动显示重置后的结论吗"）。
    @Test func tightBecomesSufficientOncePastOwnReset() {
        var m = StateClassifier.UsageMirror()
        let longAgo: Int64 = 1_000_000
        m.set("a", snapshot: UsageSnapshot(
            tier: nil,
            shortWindow: Window(usedPercent: 108, resetsAt: longAgo + 100),
            longWindow: nil
        ), fetchedAt: longAgo * 1000) // fetchedAt 远早于 resetsAt
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("a", mirror: m) == .sufficient)
    }
}

/// 7d 窗口参与判定（回归护栏）。
///
/// 现场事故：Claude Code 已经在报 "You've hit your weekly limit · resets Aug 27 at 1pm"，
/// 而 usage_cache.json 里这个账号是 `5h 11% / 7d 100%`——旧实现只看 5h，菜单栏一路绿勾。
struct LongWindowClassificationTests {

    private func mirror(short: Double, long: Double?, fetchedAt: Int64 = 0) -> StateClassifier.UsageMirror {
        var m = StateClassifier.UsageMirror()
        m.set("a", snapshot: UsageSnapshot(
            tier: nil,
            shortWindow: Window(usedPercent: short),
            longWindow: long.map { Window(usedPercent: $0) }
        ), fetchedAt: fetchedAt)
        return m
    }

    @Test func weeklyLimitedIsLimitedEvenWhenShortWindowIsIdle() {
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("a", mirror: mirror(short: 11, long: 100)) == .limited)
    }

    @Test func longWindowAloneCanBeTight() {
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("a", mirror: mirror(short: 5, long: 85)) == .tight)
    }

    @Test func shortWindowLimitIsAlsoLimited() {
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("a", mirror: mirror(short: 100, long: 20)) == .limited)
    }

    @Test func bothWindowsQuietStaysSufficient() {
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("a", mirror: mirror(short: 11, long: 72)) == .sufficient)
    }

    /// 5h 跨过自己的重置时刻只赦免 5h，不能顺手把 7d 打满的事实一起抹掉——
    /// 旧实现在这条路径上直接 `return .sufficient`，等于每 5 小时把周限流报成"正常"一次。
    @Test func shortWindowResetDoesNotForgiveLimitedLongWindow() {
        var m = StateClassifier.UsageMirror()
        let longAgo: Int64 = 1_000_000
        m.set("a", snapshot: UsageSnapshot(
            tier: nil,
            shortWindow: Window(usedPercent: 108, resetsAt: longAgo + 100),
            longWindow: Window(usedPercent: 100, resetsAt: 4_000_000_000)
        ), fetchedAt: longAgo * 1000)
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("a", mirror: m) == .limited)
    }

    /// UI 要显示"真正卡住你的那个窗口"的数字，不是永远显示 5h。
    @Test func governingWindowIsTheWorstOne() {
        let c = StateClassifier(threshold: 80)
        let snapshot = UsageSnapshot(
            tier: nil,
            shortWindow: Window(usedPercent: 11),
            longWindow: Window(usedPercent: 100)
        )
        let v = c.governing(snapshot: snapshot, fetchedAt: 0)
        #expect(v?.label == "7d")
        #expect(v?.window.usedPercent == 100)
        #expect(v?.state == .limited)
    }

    /// 并列时保留 5h：状态栏历来显示的就是这个数字，没有理由无缘无故换口径。
    @Test func governingPrefersShortWindowOnTie() {
        let c = StateClassifier(threshold: 80)
        let snapshot = UsageSnapshot(
            tier: nil,
            shortWindow: Window(usedPercent: 10),
            longWindow: Window(usedPercent: 70)
        )
        #expect(c.governing(snapshot: snapshot, fetchedAt: 0)?.label == "5h")
    }

    @Test func missingLongWindowFallsBackToShortAlone() {
        let c = StateClassifier(threshold: 80)
        #expect(c.classifyAccount("a", mirror: mirror(short: 95, long: nil)) == .tight)
        #expect(c.governing(
            snapshot: UsageSnapshot(tier: nil, shortWindow: Window(usedPercent: 95), longWindow: nil),
            fetchedAt: 0
        )?.label == "5h")
    }
}
