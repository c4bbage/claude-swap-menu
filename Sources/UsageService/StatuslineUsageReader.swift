import Foundation

/// 读取 `scripts/statusline-probe.sh` 落盘的 statusline 捕获结果，
/// 作为当前活跃账号的零请求用量来源。
///
/// 捕获文件字段名（`five_hour`/`seven_day`）与 `UsageApiClient` 的解析容错列表
/// 直接重合，因此复用同一套解析逻辑，不再单独写一份。
///
/// 只信任新鲜捕获：`captured_at` 超过 `maxAgeSec` 就当作没有，退回 API 查询，
/// 不拿陈旧数据冒充实时用量（也不信任「未来」时间戳——那只可能是钟漂移或伪造）。
struct StatuslineUsageReader: Sendable {
    private let path: URL
    private let maxAgeSec: Int64
    private let apiClient = UsageApiClient()

    init(maxAgeSec: Int64 = 1200, path: URL? = nil) {
        self.maxAgeSec = maxAgeSec
        if let path = path {
            self.path = path
        } else {
            let fm = FileManager.default
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.path = appSupport
                .appendingPathComponent("ClaudeSwapMenu", isDirectory: true)
                .appendingPathComponent("statusline_usage.json")
        }
    }

    func readFresh(now: Date = Date()) -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: path) else { return nil }
        return Self.parseIfFresh(data: data, maxAgeSec: maxAgeSec, now: now, apiClient: apiClient)
    }

    /// 拆成纯函数：不碰文件系统，方便单测覆盖新鲜度边界，不用真的落盘。
    static func parseIfFresh(data: Data, maxAgeSec: Int64, now: Date, apiClient: UsageApiClient = UsageApiClient()) -> UsageSnapshot? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let capturedAt = apiClient.numeric(json["captured_at"]) else { return nil }

        let ageSec = Int64(now.timeIntervalSince1970) - Int64(capturedAt)
        guard ageSec >= 0, ageSec <= maxAgeSec else { return nil }

        return try? apiClient.parseSnapshot(from: data)
    }
}
