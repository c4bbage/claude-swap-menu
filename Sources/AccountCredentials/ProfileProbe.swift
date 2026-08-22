import Foundation

/// 一次 `GET /api/oauth/profile` 拿齐 email / display_name / account_id / subscription_tier。
///
/// 早期实现把 profile 与 account_id 拆成两次完全相同的请求（audit P2-9），
/// 与「低频请求、规避风控」的产品前提相悖。
///
/// 字段解析改成 dict + 候选键容错（而非严格 Codable）：早期用全 Optional 的
/// `Codable` struct 直连解析，官方响应字段名一旦跟猜测的 snake_case 不一致，
/// `JSONDecoder` 对全 Optional 类型会**无声解码成功**、所有字段清一色 nil——
/// 探测「成功」了但什么都没拿到，账号只能显示 accountId 前 8 位、永远 probePending。
/// 这正是实测账号库里 `profile: {}` 的成因，不是网络失败。
struct ProfileProbe {
    static let profileEndpoint = "https://api.anthropic.com/api/oauth/profile"

    struct Probed: Sendable {
        let accountId: String?
        let profile: Profile?
    }

    func probeAll(accessToken: String) async -> Probed {
        var request = URLRequest(url: URL(string: Self.profileEndpoint)!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                return Probed(accountId: nil, profile: nil)
            }
            let result = Self.parse(data)
            if result.accountId == nil && result.profile == nil {
                Self.writeDebugPayload(data)
            }
            return result
        } catch {
            return Probed(accountId: nil, profile: nil)
        }
    }

    /// 键名容错：官方响应的确切字段名未公开固定，按 snake_case / camelCase 都试；
    /// 也容忍字段被包一层 `data`/`account`/`user` 容器。量纲不涉及，这里只是字符串取值。
    static func parse(_ data: Data) -> Probed {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Probed(accountId: nil, profile: nil)
        }
        let containers: [[String: Any]] = [top] + ["data", "account", "user"].compactMap { top[$0] as? [String: Any] }

        func firstString(_ keys: [String]) -> String? {
            for c in containers {
                for k in keys {
                    if let s = c[k] as? String, !s.isEmpty { return s }
                }
            }
            return nil
        }

        let accountId = firstString(["account_id", "accountId", "id", "uuid"])
        let email = firstString(["email", "email_address", "emailAddress"])
        let displayName = firstString(["display_name", "displayName", "name", "full_name", "fullName"])
        let tier = firstString(["subscription_tier", "subscriptionTier", "plan", "tier"])

        let profile = (email != nil || displayName != nil || tier != nil)
            ? Profile(email: email, displayName: displayName, subscriptionTier: tier)
            : nil

        return Probed(accountId: accountId, profile: profile)
    }

    /// 探测拿到 200 却一个可用字段都没解出来时，把原始响应存一份，方便照着真实字段名把上面的候选键补全。
    /// 不含 token；只在彻底解不出来时才写，不会每次探测都留痕迹。
    private static func writeDebugPayload(_ data: Data) {
        guard let dir = try? VaultPath.vaultDirectory() else { return }
        let path = dir.appendingPathComponent("profile_probe_debug.json")
        try? data.write(to: path, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }
}
