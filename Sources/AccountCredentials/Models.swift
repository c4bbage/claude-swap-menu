import Foundation

/// 账号元数据。**不含任何凭据**——access/refresh token 只存在 `AccountSecretStore`
/// 指向的、本程序自己名下的 Keychain item 里，`accounts.json` 落盘的只有这份结构体，
/// 文件泄露也拿不到任何可用凭据。
public struct Account: Codable, Equatable, Sendable {
    public let accountId: String
    public var label: String?
    public var profile: Profile?
    public var status: AccountStatus
    public let importedAt: Int64

    public init(
        accountId: String,
        label: String? = nil,
        profile: Profile? = nil,
        status: AccountStatus = AccountStatus(),
        importedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.accountId = accountId
        self.label = label
        self.profile = profile
        self.status = status
        self.importedAt = importedAt
    }

    public var displayLabel: String {
        if let label = label { return label }
        if let email = profile?.email { return email }
        if let displayName = profile?.displayName { return displayName }
        let prefix = accountId.prefix(8)
        return "acct-\(prefix)"
    }
}

public struct Profile: Codable, Equatable, Sendable {
    public let email: String?
    public let displayName: String?
    public let subscriptionTier: String?

    public init(
        email: String? = nil,
        displayName: String? = nil,
        subscriptionTier: String? = nil
    ) {
        self.email = email
        self.displayName = displayName
        self.subscriptionTier = subscriptionTier
    }
}

public struct AccountStatus: Codable, Equatable, Sendable {
    public var needsReauth: Bool
    public var probePending: Bool
    public var lastProbeAt: Int64?

    public init(
        needsReauth: Bool = false,
        probePending: Bool = false,
        lastProbeAt: Int64? = nil
    ) {
        self.needsReauth = needsReauth
        self.probePending = probePending
        self.lastProbeAt = lastProbeAt
    }
}

struct AccountVaultFile: Codable, Sendable {
    var version: Int
    var currentId: String?
    var accounts: [Account]
    /// 官方 Keychain 里的活跃身份上一次**换成另一个账号**的时刻（epoch 毫秒）。
    ///
    /// 存在的唯一理由是给 statusline 捕获定归属：`statusline_usage.json` 是一份全局
    /// 单文件，里面只有百分比和时间戳，**不带任何账号身份**，谁渲染谁覆盖。切号之后
    /// usage-service 会立刻按新的 currentId 去认领它——可那一刻新账号还没在 Claude Code
    /// 里跑过一次、根本没产生过 statusline，文件里躺的是上一个账号的数字，于是被
    /// 原样记进新账号的缓存还标成 fresh。有了这个时刻就能一句话挡掉：比它更早的捕获
    /// 不属于现在这个账号，宁可退回旧缓存也不认。
    ///
    /// 只在身份真的换了时才更新——同一账号的 access_token 轮换不算换人，那些捕获
    /// 仍然是这个账号自己产生的，照常采信。老版本文件没有这个键，解码为 nil 按 0 处理
    /// （等于不设限，退化成旧行为，不会把已有缓存全判成不可信）。
    var lastCredentialChangeAt: Int64?

    static let empty = AccountVaultFile(version: 1, currentId: nil, accounts: [], lastCredentialChangeAt: nil)
}

public enum ImportError: LocalizedError, Sendable {
    case probeFailed
    case secretStoreFailed

    public var errorDescription: String? {
        switch self {
        case .probeFailed: return "Profile probe failed; token may be invalid"
        case .secretStoreFailed: return "Failed to store credentials in Keychain"
        }
    }
}

public enum SwitchError: LocalizedError, Sendable {
    case keychainReadFailed
    case keychainWriteFailed
    case accountNotFound

    public var errorDescription: String? {
        switch self {
        case .keychainReadFailed: return "Failed to read Keychain item; switch aborted"
        case .keychainWriteFailed: return "Failed to write Keychain item; current credential unchanged"
        case .accountNotFound: return "Account not found in vault"
        }
    }
}

public enum AccountCredentialError: LocalizedError, Sendable {
    case cannotRemoveCurrentAccount

    public var errorDescription: String? {
        switch self {
        case .cannotRemoveCurrentAccount: return "Cannot remove current active account; switch to another account first"
        }
    }
}
