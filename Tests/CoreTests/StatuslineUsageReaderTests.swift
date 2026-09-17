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

    // MARK: - 捕获归属（notBeforeMs）

    /// 切号那一刻文件里躺的还是**上一个账号**的数字：新账号还没在 Claude Code 里跑过，
    /// 不可能已经产生过 statusline。照单全收就是把 A 的用量当成 B 的记进缓存还标 fresh，
    /// 最长顶掉 B 自己的真实数据 20 分钟。
    @Test func rejectsCaptureFromBeforeTheIdentityChanged() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = payload(fiveHourPercent: 42, capturedAt: 1_800_000_000 - 60)
        let switchedAt: Int64 = (1_800_000_000 - 30) * 1000
        #expect(StatuslineUsageReader.parseIfFresh(
            data: data, maxAgeSec: 1200, now: now, notBeforeMs: switchedAt) == nil)
    }

    @Test func acceptsCaptureProducedAfterTheIdentityChanged() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = payload(fiveHourPercent: 42, capturedAt: 1_800_000_000 - 30)
        let switchedAt: Int64 = (1_800_000_000 - 60) * 1000
        let snapshot = StatuslineUsageReader.parseIfFresh(
            data: data, maxAgeSec: 1200, now: now, notBeforeMs: switchedAt)
        #expect(snapshot?.shortWindow.usedPercent == 42)
    }

    /// captured_at 是秒级向下取整的，跟毫秒级的换人时刻天然有不到 1 秒的模糊带；
    /// 这条带子必须倒向"拒绝"——丢一份几秒后就会被补上的捕获，好过把上一个账号的
    /// 数字挂到新账号头上。
    @Test func sameSecondCaptureIsRejected() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = payload(fiveHourPercent: 42, capturedAt: 1_800_000_000 - 10)
        let switchedAt: Int64 = (1_800_000_000 - 10) * 1000
        #expect(StatuslineUsageReader.parseIfFresh(
            data: data, maxAgeSec: 1200, now: now, notBeforeMs: switchedAt) == nil)
    }

    /// 老账号库里没有这个时刻（解码为 nil → 0）：退化成旧行为，不把已有捕获全判成不可信。
    @Test func zeroNotBeforeKeepsLegacyBehaviour() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = payload(fiveHourPercent: 42, capturedAt: 1_800_000_000 - 600)
        #expect(StatuslineUsageReader.parseIfFresh(
            data: data, maxAgeSec: 1200, now: now, notBeforeMs: 0) != nil)
    }
}
