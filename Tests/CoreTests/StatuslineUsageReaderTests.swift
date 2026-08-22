import Foundation
import Testing
@testable import claude_swap_menu

/// statusline 混合数据源的新鲜度判定（usage-service 只信任新鲜捕获，见 StatuslineUsageReader）。
struct StatuslineUsageReaderTests {

    private func payload(fiveHourPercent: Double, capturedAt: Int64) -> Data {
        Data("""
        {"five_hour":{"percent":\(fiveHourPercent)},"captured_at":\(capturedAt)}
        """.utf8)
    }

    @Test func acceptsCaptureWithinWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = payload(fiveHourPercent: 42, capturedAt: 1_800_000_000 - 600)
        let snapshot = StatuslineUsageReader.parseIfFresh(data: data, maxAgeSec: 1200, now: now)
        #expect(snapshot?.shortWindow.usedPercent == 42)
    }

    @Test func rejectsStaleCapture() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = payload(fiveHourPercent: 42, capturedAt: 1_800_000_000 - 1201)
        #expect(StatuslineUsageReader.parseIfFresh(data: data, maxAgeSec: 1200, now: now) == nil)
    }

    /// 未来时间戳只可能是钟漂移或伪造，不当作"更新鲜"处理。
    @Test func rejectsFutureTimestamp() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = payload(fiveHourPercent: 42, capturedAt: 1_800_000_100)
        #expect(StatuslineUsageReader.parseIfFresh(data: data, maxAgeSec: 1200, now: now) == nil)
    }

    @Test func acceptsExactlyAtBoundary() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = payload(fiveHourPercent: 10, capturedAt: 1_800_000_000 - 1200)
        #expect(StatuslineUsageReader.parseIfFresh(data: data, maxAgeSec: 1200, now: now) != nil)
    }

    @Test func rejectsMissingCapturedAt() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = Data(#"{"five_hour":{"percent":42}}"#.utf8)
        #expect(StatuslineUsageReader.parseIfFresh(data: data, maxAgeSec: 1200, now: now) == nil)
    }

    /// 载荷里没有 rate_limits 字段时（statusline-probe.sh 保留旧文件的场景），解析走短窗口缺失的报错路径。
    @Test func rejectsPayloadWithoutRateLimits() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = Data(#"{"captured_at":1799999999}"#.utf8)
        #expect(StatuslineUsageReader.parseIfFresh(data: data, maxAgeSec: 1200, now: now) == nil)
    }
}
