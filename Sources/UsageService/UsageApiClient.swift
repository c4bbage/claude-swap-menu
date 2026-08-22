import Foundation

/// 解析 usage 快照的纯函数集合。
///
/// **不再包含任何发起 HTTP 请求的方法**——早期版本这里有一个 `fetchUsage(accessToken:)`
/// 直接调 `GET /api/oauth/usage`，已删除（见 `UsageService.swift` 头部注释：这条真实
/// 请求在开发期的频繁重启中把 Anthropic 接口打到过 429，用户明确要求「不需要任何的
/// 请求」）。这个类现在只做解析——被 `StatuslineUsageReader`（读本地 statusline 捕获）
/// 和测试复用，不持有 `URLSession`，因为不再有任何网络调用需要它。
final class UsageApiClient: @unchecked Sendable {
    func parseSnapshot(from data: Data) throws -> UsageSnapshot {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UsageError.parseFailed("Invalid JSON")
        }

        let tier = json["tier"] as? String
            ?? json["subscriptionTier"] as? String
            ?? json["subscription_tier"] as? String
            ?? json["plan"] as? String

        let shortWindow = parseWindow(from: json, keys: ["five_hour", "fiveHour", "shortWindow", "short_window", "5h", "window5h"])
        let longWindow = parseWindow(from: json, keys: ["seven_day", "sevenDay", "longWindow", "long_window", "7d", "window7d"])

        // 只要短窗口在就出快照；长窗口缺失降级为 nil（task T020「窗口缺失容错」）
        guard let sw = shortWindow else {
            throw UsageError.parseFailed("Short window missing")
        }

        return UsageSnapshot(tier: tier, shortWindow: sw, longWindow: longWindow)
    }

    /// 从若干候选容器键里取窗口对象并解析。
    ///
    /// 字段名容错：官方线上字段名未公开固定，已知候选为
    /// `percent` / `utilization` / `used_percentage` / `usedPercent` / `used_percent`。
    /// **量纲不做猜测**：统一按 0–100 处理（官方 statusline 文档两处确认），
    /// 仅 used/limit 回退路径需 ×100。
    func parseWindow(from json: [String: Any], keys: [String]) -> Window? {
        var windowDict: [String: Any]?
        for key in keys where windowDict == nil {
            windowDict = json[key] as? [String: Any]
        }
        guard let w = windowDict else { return nil }

        let used = numeric(w["used"]) ?? numeric(w["used_tokens"])
        let limit = numeric(w["limit"]) ?? numeric(w["limit_tokens"])

        let usedPercent: Double
        if let p = numeric(w["percent"])
            ?? numeric(w["utilization"])
            ?? numeric(w["used_percentage"])
            ?? numeric(w["usedPercent"])
            ?? numeric(w["used_percent"]) {
            usedPercent = p
        } else if let u = used, let l = limit, l > 0 {
            usedPercent = u / l * 100.0
        } else {
            return nil
        }

        let resetsAt = epochSeconds(
            w["resets_at"] ?? w["resetsAt"] ?? w["reset_at"] ?? w["resetAt"]
        )

        return Window(usedPercent: usedPercent, used: used, limit: limit, resetsAt: resetsAt)
    }

    /// NSNumber / Int / Double / 数字字符串 → Double
    func numeric(_ any: Any?) -> Double? {
        switch any {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    /// epoch 秒 / epoch 毫秒 / ISO8601 字符串 → epoch 秒
    func epochSeconds(_ any: Any?) -> Int64? {
        if let s = any as? String {
            if let d = ISO8601DateFormatter().date(from: s) {
                return Int64(d.timeIntervalSince1970)
            }
            if let v = Double(s) { return normalizeEpoch(v) }
            return nil
        }
        guard let v = numeric(any) else { return nil }
        return normalizeEpoch(v)
    }

    /// 上游若给毫秒（13 位）则折算为秒；秒级（10 位）原样返回。
    /// 判据是绝对量级而非猜测：epoch 秒在 2001–2286 年间恒小于 1e10。
    func normalizeEpoch(_ v: Double) -> Int64 {
        v > 1e11 ? Int64(v / 1000.0) : Int64(v)
    }
}

/// 其余 case（authFailed/networkUnavailable/accountNotFound/serverError/httpError/unknown）
/// 只在已删除的 `fetchUsage(accessToken:)` HTTP 方法里用得到，随它一起删了——
/// `parseSnapshot` 现在是唯一的抛错来源，只会抛这一种。
enum UsageError: LocalizedError {
    case parseFailed(String)

    var errorDescription: String? {
        switch self {
        case .parseFailed(let msg): return "Parse failed: \(msg)"
        }
    }
}
