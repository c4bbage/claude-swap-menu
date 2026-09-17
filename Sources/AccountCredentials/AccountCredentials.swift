import Foundation

/// Main module coordinator for account-credentials.
actor AccountCredentials {
    private var _currentId: String?
    private var _lastCredentialChangeAt: Int64 = 0
    /// tick 上读官方 Keychain item 失败过一次就自锁，直到某次用户主动触发的 reconcile
    /// 读成功为止。见 `reconcileCurrentAccount(allowProbe:)` 里的说明。
    private var _tickKeychainReadBlocked = false
    private var accounts: [Account]
    private let keychainAccess: KeychainAccessActor
    private let secretStore: AccountSecretStore
    private let profileProbe = ProfileProbe()

    init(
        keychainAccess: KeychainAccessActor = KeychainAccessActor(),
        secretStore: AccountSecretStore = AccountSecretStore()
    ) {
        self.accounts = []
        self.keychainAccess = keychainAccess
        self.secretStore = secretStore
    }

    // MARK: - Initialization

    func initialize() async throws {
        let file = try readVaultFile()
        _currentId = file.currentId
        _lastCredentialChangeAt = file.lastCredentialChangeAt ?? 0
        accounts = file.accounts
    }

    /// 活跃身份上一次换人的时刻（epoch 毫秒），给 usage-service 判断 statusline
    /// 捕获归属用，详见 `AccountVaultFile.lastCredentialChangeAt`。
    func lastCredentialChangeAt() -> Int64 {
        _lastCredentialChangeAt
    }

    /// 所有改 `_currentId` 的地方都走这里：身份真的换了才打时间戳。
    /// 同一账号重复赋值（例如 reconcile 确认没变、重复导入同一账号）不打——
    /// 那些情况下已有的 statusline 捕获仍然属于这个账号，不该被作废。
    private func setCurrentId(_ id: String?) {
        guard _currentId != id else { return }
        _currentId = id
        _lastCredentialChangeAt = Int64(Date().timeIntervalSince1970 * 1000)
    }

    // MARK: - §1.1 Account list and current account

    func currentAccount() -> Account? {
        guard let cid = _currentId else { return nil }
        return accounts.first { $0.accountId == cid }
    }

    func listAccounts() -> [Account] {
        accounts.sorted { $0.importedAt > $1.importedAt }
    }

    func currentId() -> String? {
        _currentId
    }

    /// 校正 `_currentId` 跟 Claude Code 官方 Keychain item 的实际状态是否还对得上。
    ///
    /// 用户可能绕开这个 app，直接在 Claude Code 里 `logout`、或者直接切到**另一个
    /// 已经导入过的账号**——官方 item 要么变空、要么变成别的账号的 token，
    /// 而 `_currentId` 还停在原地，继续显示"当前账号是 X"就是在撒谎。
    /// 只做本地 Keychain 读比对，零网络请求。调用点：app 启动、每次展开菜单/
    /// 打开账号管理窗口前（详见 AppCoordinator）。
    ///
    /// **比对的是 refreshToken，不是 accessToken**（真机踩过的坑）：access_token 是短命的，
    /// Claude Code 自己用的时候会静默刷新它自己那份，跟账号有没有变、有没有登出完全无关——
    /// 早期版本比对 accessToken，结果被这种正常的后台刷新触发误判，把仍在正常工作、
    /// 用量还在实时更新的当前账号错误置空。refresh_token 生命周期以「天」计（观察到约
    /// 27 天），不会随每次 access_token 刷新而变，才是判断"是不是同一次登录会话"的稳定依据。
    ///
    /// 三种结果：
    /// 1. 跟 `_currentId` 记的账号 refresh_token 一致 → 什么都不用变，顺带同步一下可能刷新过的 access_token。
    /// 2. 跟库里**另一个**已导入账号的 refresh_token 一致 → 说明用户直接在 Claude Code 里
    ///    切到了那个账号，不是通过本 app 的 Switch 按钮——**自动把 `_currentId` 挪过去**，
    ///    不用重新导入，也不用用户手动点 Switch 补状态。这是加第二个账号后最常见的场景：
    ///    两个账号都导入过之后，直接在 Claude Code 里来回切，本 app 自己就能跟上。
    /// 3. 两边都对不上（全新账号、logout 了、或者 refresh_token 被整代轮换掉了）
    ///    → 看下面的 `allowProbe`。导入一个**新**账号始终必须是用户主动触发的动作，
    ///    这条路径任何时候都不会自动把陌生会话变成新账号。
    ///
    /// `allowProbe` 决定第 3 种情况怎么办，两个调用场景要的东西不一样：
    ///   - `true`（展开菜单/打开账号窗口，用户主动动作）：保持原行为——先用标准身份
    ///     探针认领一次，认不回来才置空。
    ///   - `false`（调度 tick，每 10 分钟一次）：**只做本地 Keychain 读比对，一个请求都不发**。
    ///     README 承诺探针"永远不会按固定周期触发"，从 tick 里放开探针会直接违背这条。
    ///     本地对不上时什么都不做（既不探测也不置空），把判断留给下一次用户主动打开菜单：
    ///     refresh_token 刚被轮换过的当前账号在这里会暂时"对不上"，置空它只会让菜单栏
    ///     无缘无故变成"没有当前账号"，比保留上一次已知结论更糟。
    ///
    /// 让 tick 也走一遍这里，是为了收窄另一个真机问题：Claude Code 自己轮换 token 之后，
    /// 我们只有在用户碰菜单时才会把新凭据同步进 vault（`resyncIfNeeded`）。中间这段时间
    /// 里 vault 存的是上一代凭据，refresh_token 是一次性的、换过就作废——这时候切到别的
    /// 账号再切回来，写回去的就是一份已经被消费掉的凭据，Claude Code 只能报
    /// "Login expired · Please run /login"。tick 每 10 分钟同步一次，把这个丢失窗口从
    /// "你多久打开一次菜单"压到 10 分钟。注意这只是收窄不是根治：切走之后仍在运行的
    /// 旧会话再刷新一次，照样会覆盖掉官方 item。
    ///
    /// 返回值：`_currentId` 这次校正有没有指向一个新的账号（不含"从有变没有"的情况——
    /// 那种情况没有账号可刷新用量）。调用方（`AppCoordinator`）拿这个信号去触发一次
    /// `refreshNow()`：账号身份刚接上/换了的那一刻，usage-service 里存的还是这个账号
    /// 上次是"当前账号"时留下的旧缓存，不主动补一次查询，用户看到的数字就会跟身份
    /// 对不上——账号认对了、用量数字还是好几个小时前的那份，真机复现过。
    @discardableResult
    func reconcileCurrentAccount(allowProbe: Bool = true) async -> Bool {
        // tick 上一次读失败过就不再自动重试。`extractCurrentSession` 把所有失败都收成
        // 同一个 `.probeFailed`，分不出"item 不存在"和"钥匙串授权被拒/被取消"——
        // 而后者如果每 10 分钟无人值守地重试一次，用户看到的就是每 10 分钟自己弹出来
        // 一个钥匙串授权框，那个观感跟恶意软件没有区别。宁可退化成改动前的行为
        // （只在用户打开菜单时校正），也不做这种事。
        if !allowProbe && _tickKeychainReadBlocked { return false }

        guard case .success(let live) = await keychainAccess.extractCurrentSession() else {
            // 读不到官方 item 未必是登出，也可能是钥匙串锁着/授权被拒这类临时故障。
            // 只有用户主动动作那条路径才据此置空，tick 上保留上一次已知结论。
            guard allowProbe else {
                _tickKeychainReadBlocked = true
                return false
            }
            if _currentId != nil {
                setCurrentId(nil)
                try? persistVault()
            }
            return false
        }

        // 读成功：解锁 tick（用户可能刚在菜单里授权过，或者钥匙串刚解锁）。
        _tickKeychainReadBlocked = false
        let liveRefresh = live.refreshToken

        if let cid = _currentId, let stored = try? secretStore.read(accountId: cid), stored.refreshToken == liveRefresh {
            resyncIfNeeded(accountId: cid, stored: stored, live: live)
            return false
        }

        if liveRefresh != nil, let match = accounts.first(where: { account in
            (try? secretStore.read(accountId: account.accountId))?.refreshToken == liveRefresh
        }) {
            setCurrentId(match.accountId)
            try? persistVault()
            if let stored = try? secretStore.read(accountId: match.accountId) {
                resyncIfNeeded(accountId: match.accountId, stored: stored, live: live)
            }
            return true
        }

        // refresh_token 对不上任何已知账号——可能是全新会话，也可能是 Claude Code
        // 自己做了一次连 refresh_token 一起换发的刷新（真机复现过：正常使用中途，
        // access_token 和 refresh_token 一起变了，不是用户手动重新登录）。
        // 后一种情况下 Keychain blob 本身不含任何稳定标识（没有 email/account_id
        // 字段），本地比对天然分不出来，所以在置空前用已有的标准身份探针
        // （标准 Bearer，不伪装客户端，跟"Import Current Session"用的是同一条路径）
        // 认领一次：account_id 或 email 对得上已知账号，就当作同一账号的 token
        // 轮换处理，不产生新账号、不需要用户手动点 Import。
        guard allowProbe else { return false }

        if let accessToken = live.accessToken, let reclaimed = await reclaimByProbe(accessToken: accessToken, live: live) {
            let changed = _currentId != reclaimed
            setCurrentId(reclaimed)
            try? persistVault()
            return changed
        }

        if _currentId != nil {
            setCurrentId(nil)
            try? persistVault()
        }
        return false
    }

    /// 用标准身份探针（account_id 优先，email 兜底）尝试把一个 refresh_token 对不上
    /// 任何已知账号的活跃会话，认领回某个已知账号。认领成功则同步最新凭据、清掉
    /// needsReauth；探针失败或确实匹配不到任何已知账号则返回 nil，交由调用方按
    /// "陌生会话"处理（置空 `_currentId`，等用户手动 Import）。
    private func reclaimByProbe(accessToken: String, live: AccountSecret) async -> String? {
        let probed = await profileProbe.probeAll(accessToken: accessToken)

        let match: Account?
        if let pid = probed.accountId, !pid.isEmpty {
            match = accounts.first(where: { $0.accountId == pid })
        } else if let email = probed.profile?.email, !email.isEmpty {
            match = accounts.first(where: { $0.profile?.email == email })
        } else {
            match = nil
        }

        guard let matched = match else { return nil }

        try? secretStore.write(accountId: matched.accountId, raw: live.raw)
        if let idx = accounts.firstIndex(where: { $0.accountId == matched.accountId }) {
            accounts[idx].status.needsReauth = false
            accounts[idx].status.lastProbeAt = Int64(Date().timeIntervalSince1970 * 1000)
        }
        return matched.accountId
    }

    /// 同一个 refresh_token、但 access_token 不一样：大概率是 Claude Code 自己刷新过了。
    /// 顺手把最新的整个原始 blob 同步进我们自己的仓库（原样整体覆盖，理由同
    /// `AccountSecret.raw` 的注释——不摘字段重建），免得我们后面还拿着一份
    /// 已经作废的旧 access_token 去查用量、白白吃一次 401 才被动发现要重新授权
    /// （真机复现过：账号明明刚成功查过用量，却因为这个被标了 needsReauth）。
    private func resyncIfNeeded(accountId: String, stored: AccountSecret, live: AccountSecret) {
        guard stored.accessToken != live.accessToken else { return }

        try? secretStore.write(accountId: accountId, raw: live.raw)

        // accessToken(for:) 已经不再拿 needsReauth 当拦截查询的闸门了，但 UI 上还会
        // 显示这个状态——既然刚确认 refresh_token 没变、access_token 也刚更新，
        // 之前的 401 大概率就是拿着旧 token 查询触发的，清掉让展示态跟上真实情况。
        if let idx = accounts.firstIndex(where: { $0.accountId == accountId }) {
            accounts[idx].status.needsReauth = false
            try? persistVault()
        }
    }

    // MARK: - §1.2 Credential access (for usage-service)

    /// `needsReauth` 不做拦截：不管这个标记是什么，都原样把当前存的 token 递出去。
    ///
    /// usage-service 现在不再发任何真实请求（见 UsageService.swift 头部注释），
    /// 也就永远不会再有一次真实的 401 来判定"这个账号确实需要重新登录"——
    /// `needsReauth` 因此只会被 `reconcileCurrentAccount`/`resyncIfNeeded` 在本地
    /// 发现 Keychain 里的 token 变了时清掉，不会再被谁置上。留着这个字段是因为
    /// 它仍然是 `AccountStatus` 里如实反映"最后一次已知状态"的一部分，只是现在
    /// 永远不会主动去验证它是否仍然为真。
    func accessToken(for accountId: String) -> String? {
        try? secretStore.read(accountId: accountId).accessToken
    }

    // MARK: - §1.3 Import (for menu-ui)
    //
    // OAuth 带外导入（PKCE + loopback + 官方 client_id）已删除：
    // 它需要同一次浏览器登录才能拿到凭据，与 importCurrentSession() 完全同源，
    // 却多出「导入后 _currentId 与 Keychain 实际活跃账号不一致」的结构性 bug，
    // 且贴近 PRODUCT.md「不模拟官方客户端」的边界。现在唯一入口是导入当前会话。

    func importCurrentSession() async -> Result<Account, ImportError> {
        let credentialResult = await keychainAccess.extractCurrentSession()

        guard case .success(let secret) = credentialResult, let accessToken = secret.accessToken else {
            return .failure(.probeFailed)
        }

        // 同一个 refresh_token、且身份早就确定过（probePending == false）：不再重新探测。
        // account_id/email 是账号的稳定身份，一旦查到过就不会变——早期实现每次点
        // 「Import Current Session」都无条件重新发一次 `/api/oauth/profile`，哪怕
        // 探测的就是同一个已经认识的账号，等于每次重复导入都白问服务端一次。
        // 现在真正做到「每个账号身份，进程生命周期内只问服务端一次」：重复导入
        // 同一个已识别账号，只做本地凭据同步（跟 resyncIfNeeded 一样），零请求。
        // probePending 仍为 true 的账号不做这个短路——上次大概率是探测失败/网络问题，
        // 这次应该给它一次真正重试的机会，而不是永远卡在"没识别成功"。
        if let known = accounts.first(where: { account in
            !account.status.probePending
                && (try? secretStore.read(accountId: account.accountId))?.refreshToken == secret.refreshToken
        }) {
            try? secretStore.write(accountId: known.accountId, raw: secret.raw)
            setCurrentId(known.accountId)
            try? persistVault()
            return .success(known)
        }

        let probed = await profileProbe.probeAll(accessToken: accessToken)
        let resolved = resolveIdentity(probed: probed, accessToken: accessToken)
        let accountId = resolved.accountId
        let profile = probed.profile
        let importStatus = resolved.status

        // 原样整体保存官方 blob（含 rateLimitTier 等我们不认识的字段），
        // 不摘取重建——理由见 AccountSecret.raw 注释。
        do {
            try secretStore.write(accountId: accountId, raw: secret.raw)
        } catch {
            return .failure(.secretStoreFailed)
        }

        let account = Account(
            accountId: accountId,
            profile: profile,
            status: importStatus
        )

        upsertInternal(account)
        setCurrentId(accountId)

        try? persistVault()

        return .success(account)
    }

    // MARK: - §1.4 Switch (for menu-ui)

    func applySwitch(accountId: String) async -> Result<Void, SwitchError> {
        guard accounts.contains(where: { $0.accountId == accountId }) else {
            return .failure(.accountNotFound)
        }
        guard let secret = try? secretStore.read(accountId: accountId) else {
            return .failure(.keychainReadFailed)
        }

        // 原样整体写回导入时保存的官方 blob，不摘字段重建——早期实现只挑
        // accessToken/refreshToken/expiresAt/scopes 四个认识的字段拼一份新 dict 写回，
        // 结果永远漏掉 rateLimitTier 等没建模的字段，真机复现过：切完账号 Claude Code
        // 直接判定会话不完整、强制重新登录。account_id/rateLimitTier/subscriptionType
        // 这些字段官方 blob 导入时就带着，原样写回就不会再丢。
        let result = await keychainAccess.readModifyWriteClaudeAiOauth(secret.raw)

        if case .success = result {
            setCurrentId(accountId)
            try? persistVault()
        }

        return result
    }

    // MARK: - §1.5 Remove (for menu-ui)

    func removeAccount(accountId: String) async throws {
        if _currentId == accountId {
            throw AccountCredentialError.cannotRemoveCurrentAccount
        }

        guard let index = accounts.firstIndex(where: { $0.accountId == accountId }) else {
            return
        }
        accounts.remove(at: index)
        try persistVault()

        // 最佳努力：账号库才是权威状态，凭据清理失败也不回滚删除，
        // 顶多留一条拿不到 accountId 归属的孤儿 Keychain item。
        try? secretStore.delete(accountId: accountId)
    }

    // MARK: - §1.6 Status (for menu-ui)

    func accountsStatus() -> [String: AccountStatus] {
        Dictionary(uniqueKeysWithValues: accounts.map { ($0.accountId, $0.status) })
    }

    // MARK: - Internal

    /// 定主键与探测状态。
    ///
    /// 优先用接口返回的 account_id；探测失败时退而用 email 匹配已有账号，
    /// 避免同一账号重复导入时每次都拿到新 UUID、在列表里堆出重复条目（audit P2-12）。
    /// account_id 和 email 都拿不到、当前账号本来就是一条 probePending 记录、
    /// **且这次读到的 access_token 跟那条记录里存的完全一样**时，才复用它的 UUID——
    /// 三个条件缺一不可，尤其是最后这条：只看"当前账号 probePending"不比对 token，
    /// 会把「登录了一个全新账号、这个新账号探测也失败」误判成「同一账号重新探测」，
    /// 把新账号的凭据错写进旧账号的 UUID 里，两个账号的身份和凭据就此搅在一起——
    /// 这正是「加新账号前先备份当前账号」这条建议要防的那类事故。
    /// 三条都不成立才新建 UUID —— 本地确实无更稳定的身份线索。
    func resolveIdentity(probed: ProfileProbe.Probed, accessToken: String) -> (accountId: String, status: AccountStatus) {
        var status = AccountStatus()
        status.lastProbeAt = Int64(Date().timeIntervalSince1970 * 1000)

        if let pid = probed.accountId, !pid.isEmpty {
            status.probePending = false
            return (pid, status)
        }

        status.probePending = true

        if let email = probed.profile?.email, !email.isEmpty,
           let existing = accounts.first(where: { $0.profile?.email == email }) {
            return (existing.accountId, status)
        }

        if let cid = _currentId,
           let existing = accounts.first(where: { $0.accountId == cid && $0.status.probePending }),
           let existingSecret = try? secretStore.read(accountId: cid),
           existingSecret.accessToken == accessToken {
            return (existing.accountId, status)
        }

        return (UUID().uuidString, status)
    }

    private func upsertInternal(_ account: Account) {
        if let index = accounts.firstIndex(where: { $0.accountId == account.accountId }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
    }

    private func persistVault() throws {
        let file = AccountVaultFile(
            version: 1,
            currentId: _currentId,
            accounts: accounts,
            lastCredentialChangeAt: _lastCredentialChangeAt == 0 ? nil : _lastCredentialChangeAt
        )
        try writeVaultFile(file)
    }
}
