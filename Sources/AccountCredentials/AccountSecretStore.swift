import Foundation

/// 每个账号的 OAuth 凭据。
///
/// `raw` 是**原样整体保存**的官方 `claudeAiOauth` dict，不做字段级摘取——早期版本
/// 只挑 `accessToken`/`refreshToken`/`expiresAt`/`scopes` 四个认识的字段存，切换账号
/// 时用这四个字段重建一份新 dict 写回官方 Keychain item，结果**永远丢掉了
/// `rateLimitTier` 等没建模的字段**（真机验证过：官方原始 blob 里确实有这个字段，
/// 我们的存档里从进来那一刻就没有）。切完账号后 Claude Code 直接判定会话不完整、
/// 强制要求重新登录，根因就是这个——不是账号真的失效了，是我们自己写回去的凭据
/// 比原版缺字段。现在原样整体保存、原样整体写回，官方 blob 有什么字段就带什么字段，
/// 包括我们完全不认识、以后 Claude Code 可能新增的字段，也不会被我们悄悄弄丢。
/// `[String: Any]` 本身不是 Sendable，但这里装的只是 JSON 解出来的值类型
/// （String/NSNumber/Array/Dictionary），且 `raw` 是 `let`、构造后不再变，
/// 跨 actor 传递是安全的，标 `@unchecked` 而非放弃 Sendable 声明。
struct AccountSecret: @unchecked Sendable {
    let raw: [String: Any]

    var accessToken: String? { raw["accessToken"] as? String }
    var refreshToken: String? { raw["refreshToken"] as? String }
}

/// 本程序自己的 Keychain 存储：每个账号一条独立 item，
/// service 名与 Claude Code 自己的 `Claude Code-credentials` 完全区分，互不覆盖、互不影响。
///
/// `accounts.json` 只留非敏感元数据（accountId/label/profile/status/importedAt）；
/// access_token/refresh_token 只活在这里——文件泄露也拿不到任何可用凭据。
struct AccountSecretStore: Sendable {
    static let service = "com.cgy.claudeswapmenu.credentials"

    func read(accountId: String) throws -> AccountSecret {
        let store = KeychainStore(service: Self.service, account: accountId)
        return AccountSecret(raw: try store.readBlob())
    }

    func write(accountId: String, raw: [String: Any]) throws {
        let store = KeychainStore(service: Self.service, account: accountId)
        try store.writeBlob(raw)
    }

    /// 账号从库里删除时一并清理，避免残留的孤儿 item。
    func delete(accountId: String) throws {
        let store = KeychainStore(service: Self.service, account: accountId)
        try store.deleteItem()
    }
}
