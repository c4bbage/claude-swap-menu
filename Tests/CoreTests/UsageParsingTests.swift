import Foundation
import Testing
@testable import claude_swap_menu

/// 用量响应解析。
///
/// 线上字段名未公开固定，已知候选 percent / utilization / used_percentage / usedPercent；
/// 量纲则是确定的 0–100（官方 statusline 文档），故这里只对**键名**做容错，不对量纲做猜测。
struct UsageParsingTests {

    private func snapshot(_ json: String) throws -> UsageSnapshot {
        try UsageApiClient().parseSnapshot(from: Data(json.utf8))
    }

    @Test func parsesPercentKey() throws {
        let s = try snapshot("""
        {"five_hour":{"percent":23.5,"resets_at":1738425600},
         "seven_day":{"percent":41.2,"resets_at":1738857600}}
        """)
        #expect(s.shortWindow.usedPercent == 23.5)
        #expect(s.longWindow?.usedPercent == 41.2)
        #expect(s.shortWindow.resetsAt == 1738425600)
    }

    @Test func parsesAlternateKeyNames() throws {
        let utilization = try snapshot(#"{"five_hour":{"utilization":50}}"#)
        #expect(utilization.shortWindow.usedPercent == 50)

        let usedPercentage = try snapshot(#"{"five_hour":{"used_percentage":12.5}}"#)
        #expect(usedPercentage.shortWindow.usedPercent == 12.5)

        let camel = try snapshot(#"{"shortWindow":{"usedPercent":7}}"#)
        #expect(camel.shortWindow.usedPercent == 7)
    }

    /// used/limit 回退路径必须换算到 0–100，不能留 0..1。
    @Test func derivesPercentFromUsedOverLimit() throws {
        let s = try snapshot(#"{"five_hour":{"used":80,"limit":100}}"#)
        #expect(s.shortWindow.usedPercent == 80.0)
        #expect(s.shortWindow.used == 80)
        #expect(s.shortWindow.limit == 100)
    }

    @Test func normalizesResetTimestampsToEpochSeconds() throws {
        let seconds = try snapshot(#"{"five_hour":{"percent":1,"resets_at":1738425600}}"#)
        #expect(seconds.shortWindow.resetsAt == 1738425600)

        // 上游若给毫秒（13 位）折算为秒
        let millis = try snapshot(#"{"five_hour":{"percent":1,"resets_at":1738425600000}}"#)
        #expect(millis.shortWindow.resetsAt == 1738425600)

        let iso = try snapshot(#"{"five_hour":{"percent":1,"resets_at":"2025-02-01T16:00:00Z"}}"#)
        #expect(iso.shortWindow.resetsAt == 1738425600)
    }

    /// task T020「窗口缺失容错」：只缺 7d 时仍要出快照。
    @Test func toleratesMissingLongWindow() throws {
        let s = try snapshot(#"{"five_hour":{"percent":30}}"#)
        #expect(s.shortWindow.usedPercent == 30)
        #expect(s.longWindow == nil)
    }

    /// 短窗口是状态判断的依据，缺了必须报错而不是编数值（EC-01：不捏造）。
    @Test func failsWhenShortWindowMissing() {
        #expect(throws: UsageError.self) {
            _ = try snapshot(#"{"seven_day":{"percent":30}}"#)
        }
    }

    @Test func failsOnGarbage() {
        #expect(throws: UsageError.self) {
            _ = try snapshot(#"{"five_hour":{"nothing_useful":true}}"#)
        }
    }

    @Test func readsTierFromAnyKnownKey() throws {
        #expect(try snapshot(#"{"tier":"max","five_hour":{"percent":1}}"#).tier == "max")
        #expect(try snapshot(#"{"subscription_tier":"pro","five_hour":{"percent":1}}"#).tier == "pro")
    }
}
