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
}
