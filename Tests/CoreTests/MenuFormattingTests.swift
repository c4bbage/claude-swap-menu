import Foundation
import Testing
@testable import claude_swap_menu

/// 展示层格式化。usedPercent 量纲 0–100；resetsAt epoch 秒；fetchedAt epoch 毫秒。
@MainActor
struct MenuFormattingTests {

    /// 早期实现按 0..1 规范写 spec、UI 却 `Int(usedPercent)` 直显，
    /// 真实数据 23.5 会被显示成 "23%"，而规范里的 0.82 会显示成 "0%"。
    /// 现在口径统一为 0–100。
    @Test func percentTextUsesHundredScale() {
        #expect(MenuController.percentText(23.5) == "24%")
        #expect(MenuController.percentText(0.82) == "1%")
        #expect(MenuController.percentText(100) == "100%")
        #expect(MenuController.percentText(0) == "0%")
    }

    @Test func visualBarFillsProportionally() {
        #expect(MenuController.visualBar(chars: 20, percent: 0).filter { $0 == "█" }.count == 0)
        #expect(MenuController.visualBar(chars: 20, percent: 50).filter { $0 == "█" }.count == 10)
        #expect(MenuController.visualBar(chars: 20, percent: 100).filter { $0 == "█" }.count == 20)
        // 每条都恰好 20 格
        for pct in [0.0, 12.3, 50.0, 99.9, 100.0] {
            #expect(MenuController.visualBar(chars: 20, percent: pct).count == 20)
        }
    }

    @Test func visualBarClampsOutOfRangeInput() {
        #expect(MenuController.visualBar(chars: 20, percent: -5).count == 20)
        #expect(MenuController.visualBar(chars: 20, percent: 150).filter { $0 == "█" }.count == 20)
    }

    @Test func resetTextCountsDownFromEpochSeconds() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(MenuController.resetText(epochSeconds: 1_000_000 + 3_600 + 120, now: now) == "1h02m")
        #expect(MenuController.resetText(epochSeconds: 1_000_000 + 300, now: now) == "5m")
        // 已过期不显示
        #expect(MenuController.resetText(epochSeconds: 999_000, now: now) == nil)
    }

    @Test func ageTextUsesMilliseconds() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(MenuController.ageText(sinceEpochMillis: 1_000_000_000, now: now) == "just now")
        #expect(MenuController.ageText(sinceEpochMillis: (1_000_000 - 600) * 1_000, now: now) == "10m ago")
        #expect(MenuController.ageText(sinceEpochMillis: (1_000_000 - 7_200) * 1_000, now: now) == "2h ago")
    }

    // MARK: - 已过去的重置时刻（真机问题："reset 的时候是什么时候？"）

    @Test func elapsedTextCountsUpFromEpochSeconds() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(MenuController.elapsedText(sinceEpochSeconds: 1_800_000_000 - 7_800, now: now) == "2h10m")
        #expect(MenuController.elapsedText(sinceEpochSeconds: 1_800_000_000 - 2_100, now: now) == "35m")
        // 未来时刻不产生负数文案
        #expect(MenuController.elapsedText(sinceEpochSeconds: 1_800_000_100, now: now) == "0m")
    }

    /// 当天只印时分；跨天必须补日期——一条 83 小时前重置的记录光印 "04:20" 是误导。
    @Test func momentTextAddsDateOnlyWhenNotToday() {
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let sameDay = noon.addingTimeInterval(-50 * 60)
        #expect(MenuController.momentText(epochSeconds: Int64(sameDay.timeIntervalSince1970), now: noon) == "11:10")

        let earlier = noon.addingTimeInterval(-26 * 3600)
        #expect(MenuController.momentText(epochSeconds: Int64(earlier.timeIntervalSince1970), now: noon).contains("/"))
    }

    /// 账号行里用"多久之前"而不是钟点：`reset 14:10` 会被读成"14:10 才重置"。
    @Test func staleResetTextUsesElapsedNotClockTime() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = Window(usedPercent: 64, resetsAt: 1_800_000_000 - 7_800)
        #expect(MenuController.staleResetText(window, now: now) == "reset 2h10m ago")
        #expect(MenuController.staleResetText(Window(usedPercent: 64), now: now) == "reset")
    }
}
