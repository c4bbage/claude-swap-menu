import Foundation
import Testing
@testable import claude_swap_menu

/// 到点提醒排哪些窗口（真机原话："reset 后是否自动恢复 提醒"）。
///
/// 纯函数部分才是逻辑所在——`ResetNotifier` 只剩下跟 `UNUserNotificationCenter`
/// 打交道的排程，不进单测（测试进程里 `isAvailable` 本来也是 false）。
struct ResetAlertTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func input(
        short: Window,
        long: Window? = nil,
        fetchedAt: Int64? = nil,
        id: String = "acct-1",
        label: String = "a@example.com"
    ) -> ResetAlertInput {
        ResetAlertInput(
            accountId: id,
            displayLabel: label,
            snapshot: UsageSnapshot(tier: nil, shortWindow: short, longWindow: long),
            fetchedAt: fetchedAt ?? Int64(now.timeIntervalSince1970) * 1000
        )
    }

    /// 真机上遇到的形状：7d 99%、44 小时后才重置——这正是"记不住、又需要拿来安排"的那个点。
    @Test func tightLongWindowGetsAnAlert() {
        let resetsAt = Int64(now.timeIntervalSince1970) + 44 * 3600
        let alerts = ResetAlertBuilder.alerts(
            for: [input(short: Window(usedPercent: 64), long: Window(usedPercent: 99, resetsAt: resetsAt))],
            now: now)
        #expect(alerts.count == 1)
        #expect(alerts.first?.identifier == "reset|acct-1|7d|\(resetsAt)")
        #expect(alerts.first?.fireAt == Date(timeIntervalSince1970: Double(resetsAt)))
        #expect(alerts.first?.title.contains("a@example.com") == true)
    }

    /// 5h 吃紧不排：5 小时内自己就回来了，而且那通常意味着你正开着那个账号在用。
    /// 每个账号每 5 小时来一条通知是噪音。
    @Test func tightShortWindowIsNotWorthANotification() {
        let alerts = ResetAlertBuilder.alerts(
            for: [input(short: Window(usedPercent: 85, resetsAt: Int64(now.timeIntervalSince1970) + 3600))],
            now: now)
        #expect(alerts.isEmpty)
    }

    /// 打满的窗口无论长短都排——这是"现在发不出请求"，不是"用得比较多"。
    @Test func limitedShortWindowDoesGetAnAlert() {
        let resetsAt = Int64(now.timeIntervalSince1970) + 3600
        let alerts = ResetAlertBuilder.alerts(
            for: [input(short: Window(usedPercent: 100, resetsAt: resetsAt))],
            now: now)
        #expect(alerts.count == 1)
        #expect(alerts.first?.identifier.contains("|5h|") == true)
        #expect(alerts.first?.body.contains("limit reached") == true)
    }

    /// 已经过去的重置时刻不排：系统会当场投递，等于每次刷新都弹一条陈年旧账。
    @Test func pastResetIsNotScheduled() {
        let alerts = ResetAlertBuilder.alerts(
            for: [input(short: Window(usedPercent: 100, resetsAt: Int64(now.timeIntervalSince1970) - 60))],
            now: now)
        #expect(alerts.isEmpty)
    }

    /// 数字本身已知过期（跨过自己的重置时刻）时不能拿它当"这个窗口很紧"的依据。
    @Test func staleWindowIsNotUsedAsEvidence() {
        let resetsAt = Int64(now.timeIntervalSince1970) - 3600
        let alerts = ResetAlertBuilder.alerts(
            for: [input(
                short: Window(usedPercent: 108, resetsAt: resetsAt),
                fetchedAt: (Int64(now.timeIntervalSince1970) - 7200) * 1000)],
            now: now)
        #expect(alerts.isEmpty)
    }

    @Test func windowWithoutResetsAtIsSkipped() {
        let alerts = ResetAlertBuilder.alerts(for: [input(short: Window(usedPercent: 100))], now: now)
        #expect(alerts.isEmpty)
    }

    /// identifier 是 `账号|窗口|resetsAt` 三元组：同一个窗口反复同步不会堆出多条通知，
    /// 窗口翻篇（resetsAt 变了）才会是一条新的。
    @Test func identifiersAreStablePerWindowGeneration() {
        let resetsAt = Int64(now.timeIntervalSince1970) + 7200
        let make = { ResetAlertBuilder.alerts(
            for: [self.input(short: Window(usedPercent: 100, resetsAt: resetsAt))], now: self.now) }
        #expect(make().first?.identifier == make().first?.identifier)

        let next = ResetAlertBuilder.alerts(
            for: [input(short: Window(usedPercent: 100, resetsAt: resetsAt + 18_000))], now: now)
        #expect(next.first?.identifier != make().first?.identifier)
    }
}
