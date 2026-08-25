import Foundation

/// 读取 `scripts/statusline-probe.sh` 落盘的 statusline 捕获结果，
/// 作为当前活跃账号的零请求用量来源。
///
/// 捕获文件字段名（`five_hour`/`seven_day`）与 `UsageApiClient` 的解析容错列表
/// 直接重合，因此复用同一套解析逻辑，不再单独写一份。
///
/// 只信任新鲜捕获：`captured_at` 超过 `maxAgeSec` 就当作没有，退回缓存，
/// 不拿陈旧数据冒充实时用量（也不信任「未来」时间戳——那只可能是钟漂移或伪造）。
///
/// **也只信任属于当前身份的捕获**：这份文件是全局单文件，只有百分比和时间戳，
/// 不带任何账号身份，谁渲染 statusline 谁覆盖。切号/导入之后 usage-service 会立刻
/// 按新的 currentId 来认领它，可那一刻新账号还没在 Claude Code 里跑过、根本没产生过
/// statusline——文件里躺的是上一个账号的数字，照单全收就等于把 A 的用量记成 B 的，
/// 还标成 fresh 顶掉 B 自己的真实缓存，一顶最长 20 分钟。`notBeforeMs` 就是那条线：
/// 早于"身份上一次换人"的捕获一律不认，宁可退回旧缓存。
///
/// 挡不住的那一半要说清楚：同一时刻有多个 Claude Code 会话、各自跑在不同账号上时
/// （旧会话在内存里还持着切换前的凭据），它们的捕获会互相覆盖，而时间戳全都是"新"的，
/// 本地无从分辨。彻底解决要给捕获带上身份，而身份只能从凭据推——那要么把 token
/// 材料递给 statusline 脚本，要么让脚本读钥匙串，两条都比这个 bug 更糟，所以不做。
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

    func readFresh(now: Date = Date(), notBeforeMs: Int64 = 0) -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: path) else { return nil }
        return Self.parseIfFresh(data: data, maxAgeSec: maxAgeSec, now: now, notBeforeMs: notBeforeMs, apiClient: apiClient)
    }

    /// 拆成纯函数：不碰文件系统，方便单测覆盖新鲜度边界，不用真的落盘。
    static func parseIfFresh(
        data: Data,
        maxAgeSec: Int64,
        now: Date,
        notBeforeMs: Int64 = 0,
        apiClient: UsageApiClient = UsageApiClient()
    ) -> UsageSnapshot? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let capturedAt = apiClient.numeric(json["captured_at"]) else { return nil }

        let ageSec = Int64(now.timeIntervalSince1970) - Int64(capturedAt)
        guard ageSec >= 0, ageSec <= maxAgeSec else { return nil }

        // captured_at 是秒级向下取整的，跟毫秒级的换人时刻比较时天然有不到 1 秒的模糊带。
        // 严格 `>` 让这条带子倒向"拒绝"：宁可多丢一份刚好卡在切换那一秒的捕获
        // （下一次渲染几秒后就补上了），也不要把上一个账号的数字记到新账号头上。
        guard Int64(capturedAt) * 1000 > notBeforeMs else { return nil }

        return try? apiClient.parseSnapshot(from: data)
    }
}
