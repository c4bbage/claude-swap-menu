# Claude Swap Menu — 技术实现文档

> 本文档基于 `xspec/xf/PRODUCT.md` 的产品定位，描述**当前代码库的实际实现**（截至 2026-08-21，含：OAuth 带外导入删除、凭据迁出文件改存本程序自己的 Keychain item、usage-service 接入 statusline 混合数据源、menu-ui 状态栏改文字不用颜色、新增账号管理主窗口）。逐模块的设计意图与验收标准见 `xspec/xf/changes/<module>/{hld,design,contracts,data-model,task}.md`（本轮改动尚未回写到那批 spec 文档，权威口径以本文档 + 代码为准）；本文档的目的是给出一份可独立阅读、与代码保持一致的工程视角总览。

## 1. 总体架构

### 1.1 进程模型

单一 SwiftPM executable target `claude-swap-menu`，Swift 6.2 + AppKit，`LSUIElement = true`（无 Dock 图标、无主窗口，仅菜单栏常驻）。四个逻辑模块编译进同一个二进制，模块边界只是源码目录划分，不是进程/服务边界：

```
Sources/
├── AccountCredentials/   # Keychain 凭据读写、账号库、切换
├── UsageService/         # usage 接口查询、本地缓存、失败降级
├── AppScheduler/         # 低频刷新调度、指数退避、状态判断
├── MenuUI/                # 状态图标、下拉菜单
└── App/                   # 启动编排、AppCoordinator 胶水层
```

依赖方向与 PRODUCT.md 模块依赖表一致：

```
menu-ui ──▶ app-scheduler ──▶ usage-service ──▶ account-credentials
   │                              │                      ▲
   └──────────────────────────────┴──────────────────────┘
        （menu-ui 也直接读 usage-service 缓存、直接调 account-credentials 做导入/切换）
```

### 1.2 并发模型

- `AccountCredentials`、`UsageService`、`AppScheduler`（内部类型名 `AppScheduler`，对外通过 `AppSchedulerFacade` 暴露）均为 Swift `actor`，串行化各自的可变状态（账号库、缓存、退避表/镜像）。
- UI 层（`AppCoordinator`、`MenuController`、`StatusItemController`）标注 `@MainActor`。
- `AppSchedulerFacade` 是唯一的 `@unchecked Sendable` 跨 actor 门面，把 `AsyncStream<ActiveState>` 暴露给 `@MainActor` 侧订阅，避免 UI 直接持有 actor 引用。
- 账号并发刷新用 `withTaskGroup` 扇出，`InFlight`（`Set<String>`）做同账号去重，避免同一账号被多个调用者同时触发请求。

### 1.3 技术栈

| 关注点 | 选型 | 备注 |
|:---|:---|:---|
| UI | AppKit `NSStatusItem` + `NSMenu` | 非 SwiftUI，`NSMenuDelegate.menuNeedsUpdate` 驱动菜单刷新 |
| 网络 | `URLSession` | 仅 `usage-service` 一处发起真实 HTTP 请求 |
| Keychain | `/usr/bin/security` 子进程 | 非 `Security.framework`；见 §2.1 |
| 持久化 | `JSONEncoder`/`JSONDecoder` + `FileManager` | `accounts.json`、`usage_cache.json`，均 0600 |
| 配置 | `UserDefaults(suiteName:)` | `autoRefreshEnabled`/`refreshIntervalSec`/退避参数/阈值 |
| 测试 | swift-testing（`@Test`/`#expect`） | 非 XCTest（本机仅 CLT，无 Xcode） |
| 后台调度 | `Task` + `Task.sleep` 轮询 | 非 `Timer`/`DispatchSourceTimer` |

## 2. 分模块实现

### 2.1 account-credentials

**职责**：Keychain 生效凭据读写、本地账号库、导入、一键切换、删除。

**Keychain 访问**（`KeychainStore.swift`）：
- 读：`security find-generic-password -s "Claude Code-credentials" -a <user> -w`，普通参数传递（读操作不涉及敏感数据回传到 argv）。
- 写：**`security -i`（stdin 交互模式）**，把 `add-generic-password -U -s "..." -a "..." -w "<json>"` 整行通过 stdin 喂给子进程，凭据 JSON **永不出现在 argv / `ps` 输出 / 崩溃日志**里。
- 超时看门狗：`makeWatchdog(for:)` 对每次 `security` 调用起一个 10s→SIGINT / +2s→SIGTERM / +2s→SIGKILL 的三级升级任务，防止 `security` 卡在系统钥匙串授权弹窗上时把整个 actor 拖死（所有导入/切换请求会排队等一个永不返回的子进程）。

**账号库**（`VaultIO.swift` + `AccountCredentials.swift`）：
- `~/Library/Application Support/ClaudeSwapMenu/accounts.json`，目录 0700、文件 0600。
- 结构：`{version, currentId, accounts: [Account]}`；`Account` 含 `accountId / label / profile(email/displayName/subscriptionTier) / status(needsReauth/probePending/lastProbeAt) / importedAt`——**不含任何凭据**，见下方「凭据存储」。
- 反序列化失败时不崩溃：原文件重命名为 `.corrupted` 备份，重建空库。

**凭据存储**（`AccountSecretStore.swift`）：access_token/refresh_token 不落 `accounts.json`，只存在**本程序自己名下**的 Keychain item 里——service 固定为 `com.cgy.claudeswapmenu.credentials`，account 参数用 `accountId`，每个账号一条独立 item，与 Claude Code 自己的 `Claude Code-credentials` 那条完全区分、互不覆盖。复用 `KeychainStore`（同一套 `security -i` stdin 读写 + 超时看门狗），只是换了 service/account 参数，不是另一套实现。`accounts.json` 泄露也拿不到任何可用凭据；`removeAccount` 删除时一并 `secretStore.delete(accountId:)` 清理对应 item（最佳努力，清理失败不回滚账号库删除，顶多留一条孤儿 item）。

  **`AccountSecret.raw` 原样整体保存，不摘字段**（真机复现的 bug，两轮修复中的第一轮）：最初的实现把官方 `claudeAiOauth` blob 摘成四个"认识"的字段（accessToken/refreshToken/expiresAt/scopes）存起来，`applySwitch` 再用这四个字段拼一份新 dict 写回官方 item。问题是官方 blob 里其实还有别的字段——真机验证过的原始样本里有一个 `rateLimitTier`（还有 `subscriptionType`），而我们导入那一刻就永久丢了它，从未存过。切换账号时写回去的凭据因此**始终比原版缺字段**，Claude Code 拿到这份不完整的凭据后直接判定会话有问题，强制要求重新登录——用户报告的"点击切换账户后触发重新登录"，根因就是这个，不是账号真的失效了。现在 `KeychainAccessActor.extractCurrentSession()` 返回整个原始 `[String: Any]`（包在 `AccountSecret` 里过 actor 边界），`importCurrentSession`/`applySwitch`/`resyncIfNeeded` 全部原样整体存、原样整体写回，不再摘取重建——包括我们完全不认识、以后 Claude Code 可能新增的字段，也不会被悄悄弄丢。

**身份解析**（`resolveIdentity(probed:accessToken:)`）：`GET /api/oauth/profile` 返回的 `account_id` 是主键的第一选择；缺失时退而用 `email` 匹配库里已有账号（避免同账号反复导入堆出重复条目）；两者都拿不到、当前账号本来就是一条 `probePending` 记录、**且这次读到的 access_token 跟那条记录里存的完全一样**，三个条件同时成立才复用它的 UUID，不再铸一个新 UUID。

  最后这条 access_token 比对是补的一个安全修复：只看"当前账号 probePending"不比对 token，会把"Keychain 里已经换成另一个全新账号、这个新账号探测也失败"误判成"同一账号重新探测"——把新账号的凭据错写进旧账号的 UUID 里，两个账号的身份和凭据就此搅在一起。这正是「先导入当前账号做备份，再去 Claude Code 里登另一个账号，最后再导入一次」这套推荐流程里必须成立的保证：新账号导入永远拿到自己独立的 UUID，不会污染旧账号的记录。三条都不成立才新建 UUID 并标 `probePending`。

**导入**（`importCurrentSession()`，`AccountCredentials.swift`）：
- **当前唯一入口**。原先还有一条 OAuth 带外导入路径（PKCE + loopback 回调，`OAuthImporter.swift`/`PKCE.swift`）已删除——它需要与"导入当前会话"同一次浏览器登录才能拿到凭据，不带来新能力；且复用官方 client_id + loopback 回调，贴近 PRODUCT.md「不模拟官方客户端」边界；导入完成后 `currentId` 与 Keychain 实际活跃账号还可能不一致（导入 B 不会让 Keychain 里的活跃账号跟着变成 B）。删除范围详见 `xspec/xf/changes/account-credentials/hld.md` 顶部说明。
- 现在的流程：读当前 Keychain `claudeAiOauth` → **本地身份短路检查**（见下）→ 命中则跳过探测；未命中才 `ProfileProbe` 探测身份 → `resolveIdentity` → upsert 入库 + 置为当前账号 → 持久化。**导入一个新账号的前提是先在 Claude Code 里登录它**。

  **身份探测请求「每个账号一辈子只发一次」**：早期实现每次点「Import Current Session」都无条件发一次 `GET /api/oauth/profile`，哪怕探测的就是已经认识的账号——重复导入同一个账号会白白多问服务端一次。现在先比对当前 Keychain 会话的 `refreshToken` 是否跟库里某个**已经成功识别过身份**（`probePending == false`）的账号一致：一致就直接判定"这就是那个账号"，只做本地凭据同步（跟 `resyncIfNeeded` 一样的逻辑），**零请求**；账号的 `account_id`/`email` 一旦确定就不会变，没必要每次重新问。`probePending` 仍为 `true` 的账号不做这个短路——上次大概率是探测失败（网络问题/接口没返回可用字段），这次应该给它一次真正重试的机会，而不是让它永远卡在"没识别成功"、也永远没机会再试。这样每个真实存在的账号，从第一次成功识别开始，服务端请求次数就封顶在"1"——已识别账号反复重新导入（用户点了多次、或本 app 自己在 reconcile 里检测到同一账号切来切去后自动补状态）都不会再触发新的探测请求。

**切换**（`applySwitch(accountId:)`）：先从 `AccountSecretStore` 读出目标账号的凭据，再对 Claude Code 的 `Claude Code-credentials` 做 Keychain read-modify-write：读整个 blob，只替换 `claudeAiOauth` 字段，**原样保留 `mcpOAuth` 等 sibling**（PRODUCT.md 明确不做字段级修改）。若目标账号自己的凭据 item 读失败，直接 `.keychainReadFailed` 中止，不碰官方 item；若官方 item 的 blob 读失败（超时/损坏而非"确实没有这个 item"）同样中止写入，防止把用户已有的 `mcpOAuth` 一并抹掉。

**删除**：不允许删除当前活跃账号（`AccountCredentialError.cannotRemoveCurrentAccount`），必须先切走。

**当前账号校正**（`reconcileCurrentAccount()`）：`_currentId` 只在本 app 自己切换/导入时更新，用户完全可以绕开 app 直接在 Claude Code 里 `logout` 或切到另一个账号——官方 `Claude Code-credentials` item 要么变空、要么变成别的 token，`_currentId` 还停在原地，继续显示"当前账号是 X"就是在撒谎。每次展开下拉菜单（`MenuController.rebuildMenu`）或打开账号管理窗口（`AccountWindowController.showRefreshed`）之前都会跑一次，全程只读本地 Keychain，零网络请求，三种结果：

  1. 跟 `_currentId` 记的账号 refresh_token 一致 → 什么都不用变（顺带同步一下可能刷新过的 access_token，见下）。
  2. 跟库里**另一个**已导入账号的 refresh_token 一致 → 说明用户直接在 Claude Code 里切到了那个账号，不是通过本 app 的 Switch 按钮——**自动把 `_currentId` 挪过去**，不需要用户手动点 Switch 补状态。这是"多账号来回切"体验的关键一环：两个账号都导入过之后，直接在 Claude Code 里切，本 app 下次刷新自己就能跟上，不用每次都回来点一下。
  3. 两边都对不上 → 不直接置空，先试着用探针**认领**一次（见下），认领成功则等同于情形 2；认领失败（探针没拿到 account_id/email，或拿到了但确实没有匹配的已知账号）才真正置空，提示手动「Import Current Session」。

  **refresh_token 对不上时先尝试探针认领，而不是直接判"陌生会话"**（真机复现的第三个坑）：第一版的假设是 refresh_token 相对稳定（观察到约 27 天有效期），只有真正登出/换账号才会变。真机复现打脸了这个假设——**正常使用过程中**，Claude Code 有时会做一次连 refresh_token 一起换发的刷新（不只是 access_token），账号本人全程没有登出、没有切换，但本地存的那份 refresh_token 就是跟活跃会话对不上了。官方 Keychain blob 里又没有任何邮箱/account_id 之类的稳定标识（`claudeAiOauth` 只有 token/过期时间/tier 几个字段），本地比对天然分不出"这是不是同一个账号"，第一版只能兜底置空 `_currentId`，逼用户手动点一次「Import Current Session」重新认领——这正是用户反馈里"一直在用、也没登出，为什么要我再点一次导入"的根因。现在改成：置空前先用跟「Import Current Session」完全同一条路径的标准身份探针（`GET /api/oauth/profile`，标准 `Authorization: Bearer`，不额外伪装任何客户端指纹）问一次，account_id 优先、email 兜底，匹配到已知账号就当作"同一账号的一次 token 轮换"直接认领（同步新凭据、清掉 `needsReauth`），不产生新账号，也不需要用户再手动操作。**这确实比之前多了一次真实请求**——但只在"refresh_token 对不上任何已知账号"这个真正需要区分"是同一账号轮换了 token 还是真的换了个新账号"的时刻才触发一次，不是定时轮询，也不是对每个账号反复重试；跟"每个账号身份一辈子只问一次服务端"的既有约束是同一个精神，只是把触发条件从"探测状态未知"扩展到"refresh_token 突然认不出了"。

  **认领成功之后，得顺手补一次 `refreshNow()`，不然身份对上了、数字还是旧的**（同一次真机诊断里发现的第四个坑，跟上面这个坑是一体两面）：`reconcileCurrentAccount()` 只负责把 `_currentId` 接回正确的账号，不碰 usage-service 的缓存——而 usage-service 给某个账号的数字，只有在它是"当前账号"的那段时间里才会被 statusline 持续刷新，非当前账号的那段时间只能原地留着最后一次的旧快照。也就是说：账号从"认不出"变回"认出了"的那一刻，它对应的缓存条目大概率还停在**它上一次是当前账号时**留下的旧数字——身份修好了，状态栏/菜单里的百分比却还是好几个小时前的，得等下一次低频 tick（默认 10 分钟）才会自己追上，中间这段时间看着像是"改了但没生效"。现在 `AccountCredentials.reconcileCurrentAccount()` 改成返回一个 `Bool`（这次校正有没有真的换了 `_currentId` 指向的账号），`AppCoordinator.reconcileCurrentAccount()` 拿到 `true` 就立刻补一次 `_scheduler.refreshNow()`——跟 `applySwitch`/`importCurrentSession` 成功后补刷新是同一个理由、同一个模式，只是补的时机从"用户主动点了切换/导入"扩展到"reconcile 自己发现账号变了"。**§2.6 之后这个返回值收紧了一点**：探针认领回来的如果就是原来那个账号（token 被整代轮换、身份没变），现在返回 `false` 不再补刷新——身份没换人就不会打 `lastCredentialChangeAt` 时间戳，已有的 statusline 捕获仍然属于这个账号、缓存本来就是对的，这一次刷新纯属多余。只有真的换了账号才补。这次 `refreshNow()` 本身仍然是零新增网络请求：拉的是 Claude Code 自己产生的本地 statusline 捕获文件，不发任何真实 API 请求。

  **比对的是 refreshToken，不是 accessToken**（真机踩过的坑，第一版就是拿 accessToken 比的）：access_token 是短命的，Claude Code 自己用的时候会静默刷新它自己那份，跟账号有没有变、有没有登出完全无关——真机复现过：菜单栏图标突然变成 `?`、顶部摘要说"没有用量数据"，但那个账号自己的用量子菜单里数据其实还是新鲜的、数字还在正常变化，账号库文件里 `currentId` 已经被置空。refresh_token 生命周期以「天」计（观察到约 27 天），不会随每次 access_token 刷新而变，才是判断"是不是同一次登录会话"的稳定依据，现在改成比对它。

  同一个 refresh_token、但 access_token 不一样时（Claude Code 刚刷新过自己那份），顺手把新的 access_token 同步进 `AccountSecretStore`。

  这套机制只能覆盖"客户端层面的会话变了"（缺失/换了别的账号），覆盖不了"logout 是否连带把 refresh_token 在服务端吊销掉了"——这一点没有确认过 Claude Code 的实现细节，也不打算为了确认它去多发一次请求。真被吊销的情况由已有的被动链路兜底：那个账号下次被查用量时会收到 401，走 `UsageService` 现有的 `authFailed → markNeedsReauth` 分支，UI 上标成 `(reauth)`。

  **`needsReauth` 不再是拦截查询的硬闸门**（真机复现的第二个坑）：早期实现里 `accessToken(for:)` 一旦发现某账号 `needsReauth == true` 就直接返回 `nil`，usage-service 连真实请求都发不出去——这个标记变成了一个**永远打不开的单向锁**：只有 `resyncIfNeeded` 能清掉它，而那只在 Keychain 里的 access_token 相比我们仓库存的那份变了时才触发（说明 Claude Code 自己刷新过），且只在你打开菜单/管理窗口时被调用。如果 Claude Code 那段时间没有理由主动刷新（比如你没在那个账号里发消息），access_token 原地不动，这个信号永远等不到，`needsReauth` 卡死，状态栏停在几十分钟前不会自己恢复——真机复现过 55 分钟没有任何更新，账号一直卡在 "needs re-auth"。现在 `accessToken(for:)` 始终把当前存的 token 递出去，交给 usage-service 按正常的低频节奏（仍然受 `AppScheduler` 的退避调度约束，不是解除频率限制）去试；`UsageService.fetchUsage` 的成功分支现在会主动调用 `markNeedsReauth(needsReauth: false)` 清掉标记——这是之前完全缺失的一步，`needsReauth` 原来只有"置上"从没有"清掉"的路径。`needsReauth` 现在纯粹是"上次失败原因"的展示态，不再影响下一次是否发得出请求。`markNeedsReauth` 顺带加了值不变就跳过写盘的判断，避免每次成功查询都触发一次不必要的 `accounts.json` 落盘。

**`ProfileProbe`**：一次 `GET /api/oauth/profile`（Bearer）拿齐 `email/display_name/account_id/subscription_tier` 四个字段，任一探测失败整体降级，不影响导入主流程（凭据仍然入库，只是显示键退化为 `accountId` 前 8 位）。

  **实测踩过的坑**：最初用全 Optional 的 `Codable` struct 直连解析响应。官方字段名从未公开确认过，一旦猜的 snake_case 键名对不上，`JSONDecoder` 对着一个全 Optional 类型的 200 响应会**无声解码"成功"**——所有字段清一色 nil，探测流程完全走完却什么都没拿到。真机验证时账号库里出现的 `"profile": {}` + 永远 `probePending: true` 就是这个成因，不是网络失败。现在改成 dict + 候选键容错（`ProfileProbe.parse`，风格与 `UsageApiClient.parseWindow` 一致）：同时尝试 snake_case/camelCase 键名，并容忍字段被包一层 `data`/`account`/`user` 容器；一个字段都没解出来时 `profile` 明确是 `nil`（不再是全字段为空的占位对象），`resolveIdentity` 才能正确落入"探测失败"分支。仍然彻底解不出来（拿到 200 但候选键全部落空）时，把原始响应体存一份到 `~/Library/Application Support/ClaudeSwapMenu/profile_probe_debug.json`（0600，不含 token），方便照着真实字段名把候选键补全——不需要我再替你多发一次请求去猜。单测见 `Tests/CoreTests/ProfileProbeTests.swift`。

### 2.2 usage-service

**职责**：给出各账号用量快照，**不再发起任何真实网络请求**。

> **重大变更（2026-08-21，两轮修复中的第二轮）**：早期实现在"statusline 优先"之外还有一条 `GET /api/oauth/usage` 的真实请求兜底，覆盖非当前账号。这条路已删除。删除原因是真实事故：开发期频繁重建/重启这个 app，每次启动 `app-scheduler` 都会立刻 tick 一次，触发这条兜底路径，短时间内攒出的请求量把 Anthropic 自己的 usage 接口打到 **429**（用零凭据的探测请求实测复现——DNS/连通性完全正常，命中的是速率限制，不是网络故障）。用户随后明确要求「不需要任何的请求，所有的 status 同步、账户管理都是本地的」。现在的行为：
> - **当前活跃账号**：statusline 的零请求本地捕获（见下）。
> - **非当前账号，或 statusline 暂时没有新鲜捕获**：直接读本地缓存里的旧数据，`fresh = false`，不发请求。
> - **代价是明确的**：非当前账号从此不会再有实时数字，只能看到它最后一次作为当前账号时留下的快照，除非切到它、等 Claude Code 自己产生新的 statusline 捕获。这与 PRODUCT.md「一眼看到所有账号用量」的原始设想有出入——是用户在权衡"多账号实时可见"与"零请求"之后明确选择的取舍，不是遗漏。

**statusline 数据源**（`StatuslineUsageReader.swift`）：`fetchUsage(accountId:)` 判断 `accountId` 是否为当前活跃账号，且 `~/Library/Application Support/ClaudeSwapMenu/statusline_usage.json` 里有新鲜捕获（`captured_at` 在 `maxAgeSec`=1200s 内、不接受"未来"时间戳、且**晚于活跃身份上一次换人的时刻** `notBeforeMs`，见 §2.6 第 1 条）——命中直接用，不发一次 HTTP。该文件由 `scripts/statusline-probe.sh` 写入，字段名（`five_hour`/`seven_day`）与 `UsageApiClient` 的解析容错逻辑直接复用。

  **已接入用户真实的 `~/.claude/statusline-command.sh`**（2026-08-21，经用户明确同意后接入）：原脚本第 4 行 `input=$(cat)` 之后插入一个守卫块：
  ```sh
  if [ -x "/Users/cgy/wkgit/claude-swap-menu/scripts/statusline-probe.sh" ]; then
      printf '%s' "$input" | /Users/cgy/wkgit/claude-swap-menu/scripts/statusline-probe.sh >/dev/null 2>&1 || true
  fi
  ```
  三处兼容性考虑，逐条对应用户提出的「注意兼容/注意 exists」：
  - **exists 判断**：`[ -x FILE ]` 显式判断探针脚本还在不在（POSIX sh 语法，宿主脚本是 `#!/bin/sh` 不是 bash，没用任何 bashism）——仓库被移动/删除时这个块直接跳过，不报错、不影响其余渲染逻辑。
  - **不消耗宿主的 stdin**：`$input` 已经是宿主在第 4 行读完存进变量的内容，我们只是 `printf` 出一份拷贝喂给探针，宿主后面几十行照常用同一个 `$input` 变量，不受影响。
  - **绝不让探针的失败传导出去**：`>/dev/null 2>&1` 吞掉探针的所有输出（宿主脚本最后一行 `printf` 才是 Claude Code 真正渲染的内容，探针决不能往这条通道里混任何字符），`|| true` 保证不管探针内部 `set -euo pipefail` 触发了什么错误，这个管道的退出码永远是 0，即便宿主脚本以后被人加上 `set -e` 也不会被这一行拖垮。
  - 改动前用 `cp` 打了一份带时间戳的备份（`statusline-command.sh.bak-claudeswapmenu-<timestamp>`，与用户已有的 `settings.json.bak*` 系列并存，不覆盖）；改动后 `sh -n` 校验语法、`diff` 确认原文件其余部分逐字节未变、并用一段真实结构的样例 payload 跑过一次全流程——确认统计信息正常渲染、探针文件正确落盘；又单独测过 `rate_limits` 缺失的场景（免费版账号/会话刚开始时的真实情况），确认宿主脚本照常渲染、退出码 0、探针不写文件（不拿旧数据充数）。

**字段解析容错**（`UsageApiClient.parseSnapshot`/`parseWindow`）：这个类现在**只做解析，不持有 `URLSession`、不发任何请求**——被 statusline 读取路径和测试复用。官方响应字段名未公开固定，解析时对**键名**做多候选容错（`five_hour`/`fiveHour`/`shortWindow`/`5h`…作为容器键；容器内 `percent`/`utilization`/`used_percentage`/`usedPercent`/`used_percent` 任一命中即用），但**量纲不猜测**——统一按 0–100 处理（与官方 Claude Code statusline 文档确认的口径一致）；只有 `used/limit` 回退路径才需要 `×100` 换算。短窗口（5h）解析不出则整体判定失败（`UsageError.parseFailed`，不编造数值）；长窗口（7d）缺失时容忍为 `nil`。

`resets_at` 归一化（`epochSeconds`/`normalizeEpoch`）：接受 epoch 秒、epoch 毫秒（按数量级 `> 1e11` 判定）、ISO8601 字符串三种输入，统一转成 epoch **秒**输出。

**降级路径**（`UsageService.fetchUsage` → `cachedFallback`）：statusline 没命中时，直接读本地缓存——有旧快照就带着 `fresh = false` 返回（`status = .ok`，`app-scheduler` 按「未真正发起请求」分类为 `neutral`，不推进退避）；完全没缓存过（账号刚导入，从没当过活跃账号）则返回 `.noData`（分类为 `failure`，会推进退避——这是当前架构下唯一还会触发退避的场景）。`InFlight`（`Set<String>`）继续做同账号并发去重，避免同一账号被多个调用者同时处理。

**缓存**（`UsageCache.swift`）：`~/Library/Application Support/ClaudeSwapMenu/usage_cache.json`，内存镜像 + 落盘，目录 0700、文件 0600，`{accountId: {snapshot, fetchedAt, sourceFresh}}`。

### 2.3 app-scheduler

**职责**：低频轮询、指数退避、账号状态判断、菜单栏图标状态流。

**Tick 循环**（`SchedulerEngine.swift`）：`Task` 里 `while !Task.isCancelled { tick(); sleep(refreshIntervalSec) }`，间隔默认 600s（10 分钟），可在 Settings 子菜单调整为 5/10/30/60 分钟或整体关闭。每次 tick：
1. 按 `BackoffTracker.shouldRefresh` 过滤出允许刷新的账号（跳过仍在退避期的账号）；
2. `withTaskGroup` 并发拉取这些账号的用量；
3. 每个结果写入 `StateClassifier.UsageMirror`（内存镜像，非持久化）；
4. 按结果分类结果调用 `applyBackoff`；
5. 重新分类全部账号状态 + 当前账号的 `ActiveState`，通过 `AsyncStream` 广播给 UI。

**退避记账口径**（`backoffOutcome(for:)`）：判据是 **`fresh`**，不是"有没有快照"——降级结果同样带旧快照，只按 `fresh` 才算真实发生过一次网络往返：
- `status == .ok && fresh == true` → `.success`（清零退避）
- `status` 为失败态（`noData`/`authFailed`/`networkUnavailable`/`accountNotFound`） → `.failure`（推进退避）
- `status == .ok && fresh == false`（同账号去重命中缓存，没真发请求） → `.neutral`（不改动退避表）

**退避算法**（`BackoffTracker.delaySeconds`）：`delay = min(base * 2^failures, cap)`，默认 `base=600s, cap=1800s`。实现上**先把移位量封顶在 31 位再做乘法溢出检测**（`multipliedReportingOverflow`），而不是直接 `base * (1 << failures)` 再 `min`——原始写法在约 54 次连续失败（cap=1800s 时约 27 小时）时整数溢出会 trap 崩溃。

**状态判断**（`StateClassifier.swift`）：**5h 和 7d 两个窗口分别判，取更坏的那个**——`usedPercent >= 100 → limited`（额度打满，现在一个请求都发不出去），`>= threshold(80.0) → tight`，否则 `sufficient`；无快照 → `noData`。阈值与 `usedPercent` 同为 0–100 量纲（`Config.stateThreshold = 80.0`，`autoSwitchThreshold = 90.0` 为 V2 预留、MVP 不生效）。当前活跃账号的分类结果驱动菜单栏图标形状。

**跨过窗口自己的重置时间会自动恢复，不用等抓到新数据**（`Window.isStalePastReset`，真机反馈"五个小时后会不会自动显示重置后的结论"）：`resetsAt` 早先只用来算倒计时文案，从没被当过判断依据——`fetchedAt`（缓存这份快照的时刻）如果早于 `resetsAt`，说明这个 `usedPercent` 描述的是上一个窗口，新窗口早开始了，只是还没抓到新数据，旧数字（可能还是三位数的超额值）会一直显示到真的抓到新数据为止，哪怕已经过了重置时间很久。现在 `StateClassifier.verdict(for:)` 会先检查这个条件，命中就把**那一个窗口**判成 `.sufficient`（不再判 tight）——注意只赦免跨过重置的那个窗口，5h 重置了不代表 7d 也重置了（见 §2.6 的第 2 条）——这个检查零请求、纯本地时间戳比较，在下一次 tick（默认最多 10 分钟）就会自动生效，不需要用户做任何操作，也不需要真的抓到新数据。展示层（状态栏 tooltip、下拉菜单摘要行/子菜单、账号管理窗口）同步做了对应处理：命中时不再显示那个已知过期的百分比，改成明确的 "reset — awaiting fresh data" 文案，而不是继续显示一个已知不对的数字，也不会为了好看而编一个 0% 出来。单测见 `Tests/CoreTests/WindowStalenessTests.swift`。

### 2.4 menu-ui

**状态栏不用颜色**（`StatusItemController.swift`）：早期版本用 `NSBezierPath` 画色块图标（绿/红/灰/黄），已删除（`StatusColors.swift` 整个文件移除）。第一版改成纯文字（`"C 37%"`），能用但太像占位符——字母 `C` 本身不是图标。第二版换成 SF Symbol，但用的是形状各异的符号（`gauge.medium`/`exclamationmark.triangle`/`arrow.triangle.2.circlepath`），实测反馈想要「加个框、保持透明」。现在统一成 **`.circle` 结尾的符号**，视觉上都带一圈细边框，状态靠**图标形状**区分，颜色维度完全不用（符合「不能用颜色展示」的要求）；符号是系统模板图（template image），本身就是单色透明背景，不用额外处理就满足「保持透明」——所有候选符号名都在本机跑过一次性验证脚本确认真实存在，不是照着猜：
  - sufficient：`checkmark.circle` + 百分比
  - tight：`exclamationmark.circle` + 百分比 + `!`
  - limited：`xmark.circle` + 百分比 + `!!`（额度打满，必须换号或等重置——跟"紧张"是两回事，不能共用一个图标）
  - noData：`questionmark.circle` + "—"
  - operating（切换/导入/刷新进行中的瞬态）：`arrow.triangle.2.circlepath.circle` + "···"

  **没有直接用 Claude 官方图标**：这是非官方第三方工具，还管着真实账号切换，菜单栏顶着和官方完全一样的图标容易被误认成 Anthropic 自己的产品，是品牌误导风险，没有做。

  百分比是**当前活跃账号**里那个"真正卡住你"的窗口（`StateClassifier.governing`），取自 `UsageService.cachedSnapshot(for:)`，不是编出来的占位符——通常就是 5h，但 7d 更坏时显示 7d 并带上 `7d ` 前缀说明换了口径。下拉菜单内部也同步做了这版视觉更新：账号列表顶部的摘要行、每个账号行都换成 `symbolImage()`（`checkmark.circle.fill`/`circle` 表示是否当前账号）+ 内联百分比，不用再展开子菜单才能看到数字。

  **重置倒计时提到状态栏 tooltip + 下拉菜单顶部摘要行**（真机反馈两次问到"不知道什么时候恢复"）：这个信息本来就有（`MenuController.resetText`），但只在每个账号的展开子菜单里才看得到，得多点一层。现在鼠标悬停在状态栏图标上（不用点开菜单）、以及下拉菜单顶部摘要行（不用展开子菜单）都能直接看到，如 `Claude Swap Menu — Tight — consider switching · resets in 1h19m`。`AppCoordinator.currentUsageInfo()` 把百分比和重置时间一起算好传给 `StatusItemController.update(...)`。

**菜单构建**（`MenuController.swift`）：
- `Model` 结构体缓存"账号列表 + 当前账号 + 各账号状态 + 各账号快照"这份渲染所需的全部数据。`NSMenuDelegate.menuNeedsUpdate` 会**先用手上已有的 `Model` 同步建完菜单**（不让用户点开时空等异步结果），再异步拉一次最新数据、完成后就地重建。
- 每个菜单项显式设置 `item.target = self`。`target = nil` 的 action 会走响应链查找处理者，而 `MenuController` 不在 `LSUIElement` 应用的响应链上——不显式设置的话，点击不会有任何反应（属于本轮修复项，是纯 AppKit 的坑，不是逻辑 bug）。
- Settings 子菜单：Auto Refresh 开关 + 5/10/30/60 分钟间隔选择，直接读写 `AppScheduler.autoRefreshEnabled` / `refreshIntervalSec`（转发到 `AppCoordinator.setAutoRefresh/setRefreshInterval`）。
- 新增「Manage Accounts...」菜单项，打开账号管理主窗口（见下）。
- 纯函数格式化器（可单测，无需起 App）：`percentText`（0–100 取整加 `%`）、`visualBar`（字符条形图，`█`/`░`）、`resetText`（epoch 秒转 "Xh Ym" 倒计时）、`ageText`（epoch 毫秒转 "N分钟前"）。状态栏的百分比文字也复用这个 `percentText`。

**账号管理主窗口**（`AccountWindowController.swift`，新增）：独立 `NSWindow`，与下拉菜单**分工而非替代**——下拉菜单继续做日常快捷操作（导入/刷新/设置），主窗口做账号管理的完整视图。纯代码搭 UI，无 XIB/Storyboard，风格与其余手写 AppKit 代码一致。

  第一版只有一行 `displayLabel` + Switch/Remove 两个按钮，实测反馈"信息太少、不好看"。现在每个账号是一张卡片（`NSBox`，圆角+描边，当前账号额外浅色底），信息密度对齐下拉菜单展开子菜单能看到的东西：
  - 头部：状态图标（`checkmark.circle.fill`/`circle`）+ 账号名 + 状态标记（needs re-auth / pending）+ Switch/Remove 按钮
  - 用量区：tier（有值才显示这一行，接口目前从没回过这个字段，所以正常情况下你不会看到它——早期版本这里写的是 `tier ?? "Unknown"`，每次都硬凑一行没信息量的 "Tier: Unknown"，已改成没有就不显示这一整行）、5h/7d 用量条（等宽字体的字符条形图，`MenuController.visualBar`）+ 百分比 + 重置倒计时、"Updated Xm ago"；没有用量数据时显示 "No usage data yet" 而不是空白

  **布局最终改成完全手算 `NSRect`，不用 NSStackView / Auto Layout**（真机反复复现的坑，两版基于 Auto Layout 的实现都没修好卡片叠在一起）：
  - 第一版：卡片列表的 `NSStackView` 直接当 `window.contentView`，`rebuild()` 里紧接着 `addArrangedSubview` 之后同步读 `stack.fittingSize` 决定 `window.setContentSize(...)`，读到的是布局引擎还没跑完一轮的过期尺寸，外加每张卡片内部还各自写死了一个 440pt 的宽度常量，跟外层容器实际宽度各算各的。
  - 第二版：改成标准的 `NSScrollView` + flipped document view + 全程 Auto Layout 约束（宽度锚定链、无写死像素值），这是 Apple 文档推荐的标准写法，理论上该稳——**真机验证下仍然复现叠在一起**（截图可见两张卡片的 7d 行和 Updated 行压在同一个位置，5h 行和头部整行消失）。跟 `NSBox.contentView` 搭配自定义 Auto Layout 子视图时，box 该不该按 contentView 的 intrinsic content size 自动撑高，这个行为在嵌套 stack view 的组合下不可靠——具体是哪一层求解出了错误尺寸，脱离真机没法进一步定位。
  - 现在这版**完全不用 NSStackView，也不用 Auto Layout 约束**：每张卡片、每一行文字/按钮的 `NSRect` 都是手算的，纵向位置靠一个从 `windowMargin` 开始累加的 `y` 游标推进——每张卡片按自己需要展示的行数（tier 有没有 / 7d 有没有 / 更新时间）算出精确高度，下一张卡片的起始 y 就是"当前 y + 这张卡片高度 + 固定间距"，没有任何隐式尺寸协商，`y` 单调递增这件事本身保证了卡片之间不可能重叠——这份布局代码本身即是最终布局结果，不是"描述约束、指望求解器算出预期答案"。用一段独立脚本跑过这套算法确认过：两张分别 3 行/1 行内容的卡片，算出来严格是 `(16,16,400,90)` 和 `(16,118,400,58)`，中间隔着 12pt 空隙，不重叠。

  `showRefreshed()` 现在除了拉账号列表，还会挨个拉 `coordinator.cachedSnapshot(for:)` 填充用量区。当前活跃账号那一行的 Switch/Remove 都直接禁用（Switch 是因为已经是当前账号没什么可切；Remove 对应 `AccountCredentialError.cannotRemoveCurrentAccount`）——禁用比点了才报错更直接。切换/删除的动作和 `MenuController` 的下拉菜单版本走同一个 `AppCoordinator.applySwitch`/`removeAccount`，只是入口不同，操作后立即调用 `showRefreshed()` 重新拉数据并在窗口内刷新，不需要关闭重开。窗口现在也是可调整大小的（`.resizable`），账号多起来卡片撑高时不会被截断。

  **窗口外观：跟随系统默认，不额外定制**：中间试过用 `NSVisualEffectView` 自己做毛玻璃背景（`.sidebar` 材质 + `titlebarAppearsTransparent`），结果标题栏透明了、内容区却还是不透明纯色，两截拼在一起比默认窗口还不统一，且反馈明确要求「跟随系统默认，不需要大改」。现在退回普通 `NSWindow` 的标准长相——不设置 `titlebarAppearsTransparent`/`isOpaque`/自定义 `contentView` 材质，`contentView` 就是 `stack` 本身，背景色是系统默认的 `windowBackgroundColor`。卡片（`NSBox`）内部的颜色仍然全部用系统语义色（`.separatorColor`/`.controlBackgroundColor`/`.selectedControlColor`），这些本身就是"系统怎样就怎样"——浅色/深色模式切换会自动跟着变，不是写死的 RGB。

  下拉菜单里的「Switch to this account」只在**非当前**账号的子菜单里出现——只有一个账号时天然看不到它，容易让人以为切换功能没做，其实一直都在，只是账号数 <2 时无处可显。主窗口的 Switch 按钮解决了同样的可见性问题：多账号时两个入口都在，少账号时至少还有一处能看到（虽然同样是禁用态）。

### 2.5 App（启动编排）

**`Entry.swift`**：`@main` 里按依赖顺序构造：`AccountCredentials` → `UsageService.create(accountCredentials:)` → `AppScheduler.create()` + `initialize` → `ac.initialize()`（加载账号库）→ 组装 `AppCoordinator` → `menuController.setCoordinator` → `scheduler.start()` → 订阅 `scheduler.activeState` 驱动图标。

**SIGTERM 处理**：`installSigtermHandler()` 用 `DispatchSource.makeSignalSource` 注册，事件里 `MainActor.assumeIsolated { NSApplication.shared.terminate(nil) }`；source 存在 `static var sigtermSource` 里防止提前释放。launchd `KeepAlive.SuccessfulExit=false` 下 `launchctl bootout` 发送的 SIGTERM 才能走到优雅退出，而不是被默认动作直接杀掉进程。

**`AppCoordinator`**：`@MainActor` 胶水层，把各 actor 的异步接口收敛成 UI 好用的形状，同时维护 `_isOperating`/`_currentActiveState` 两个瞬态并驱动状态栏文字（切换/刷新期间显示 `"C ···"`）；`setActiveState`/`setOperating` 都是 `async`——需要现查当前账号的缓存快照来算百分比文字，不再是纯同步的颜色映射。另外持有 `AccountWindowController`，`openAccountWindow()` 转发菜单的「Manage Accounts...」点击。

  **导入/切换成功后立即 `_scheduler.refreshNow()`**（`applySwitch`/`importCurrentSession` 内，实测发现的问题）：早期实现导入或切换成功只 `rebuildMenu()`，新账号的用量要等下一次低频 tick（默认 10 分钟）才会出现，状态栏在此之前一直显示"无数据"，看起来像是没生效。现在成功分支会立刻触发一次手动刷新（复用已有的、忽略退避的 `refreshNow` 路径），新账号导入/切换后几秒内就能看到用量。

### 2.6 一次真机诊断：账号 limit 之后，界面在骗人

背景是一份现场记录：Claude Code 终端里已经在报 `You've hit your weekly limit · resets Aug 27 at 1pm`，同一时刻 `usage_cache.json` 里这个账号写着 `5h 11% / 7d 100%（重置 8/27 13:00）`，而菜单栏顶着一个绿色的 `checkmark.circle 11%`。四个独立的缺陷叠在一起，逐条记下来。

**1. statusline 捕获没有身份，切号后被错记到新账号头上。** `statusline_usage.json` 是全局单文件，字段只有百分比和 `captured_at`，**不带任何账号标识**，谁渲染 statusline 谁覆盖。而 `applySwitch` 成功后立刻 `_currentId = 新账号` 并触发 `refreshNow()`（§2.5 那条"切换后立即刷新"），这一刻新账号还没在 Claude Code 里跑过任何一条消息、根本没产生过 statusline——文件里躺的是**上一个账号**的数字，却被原样写进新账号的缓存，还标成 `fresh: true`，最长顶掉真实数据 20 分钟（`maxAgeSec`）。`importCurrentSession` 和 reclaim 路径同理。

  修法是给捕获定归属：`AccountVaultFile.lastCredentialChangeAt` 记下"活跃身份上一次换成另一个账号"的时刻（毫秒），`StatuslineUsageReader` 只采信 `captured_at` 晚于它的捕获，早的一律不认、退回旧缓存。所有改 `_currentId` 的地方统一走 `AccountCredentials.setCurrentId(_:)`，只有身份**真的换了**才打时间戳——同一账号的 access_token 轮换不算换人，那些捕获仍然属于它自己。`captured_at` 是秒级向下取整的，跟毫秒时刻比较有不到 1 秒的模糊带，判据用严格 `>` 让这条带子倒向"拒绝"：丢一份几秒后就会被重新渲染补上的捕获，好过把 A 的用量挂到 B 头上。

  **挡不住的那一半照实说**：同一时刻有多个 Claude Code 会话、各自跑在不同账号上时（切换前启动的旧会话在内存里还持着旧凭据），它们的捕获会互相覆盖，时间戳全都是"新"的，本地无从分辨。要根治得让捕获带上身份，而身份只能从凭据推——要么把 token 材料递给 statusline 脚本，要么让脚本去读钥匙串，两条都比这个 bug 本身更糟，所以不做。

**2. 状态分类从来没看过 7d 窗口。** `StateClassifier.classifyAccount` 只读 `shortWindow`，`longWindow` 在整个判定链路里没有出现过一次。7d 是独立的一条限流轴，打满了照样谁都动不了，不能因为 5h 宽裕就说这个账号可用——现场那份 `5h 11% / 7d 100%` 被判成 `sufficient`，就是这么来的。更糟的是 `isStalePastReset` 那条捷径：5h 一跨过自己的重置时刻就 `return .sufficient` 结束整个账号的判定，等于每 5 小时把"周额度已打满"这件事主动抹掉一次。

  现在两个窗口分别出 `WindowVerdict`（结论 + 是哪个窗口 + 这份数字是否已知过期），账号状态取更坏的那个；`isStalePastReset` 只赦免它自己那个窗口。同时给 `UsageState` 加了独立的 `limited` 档：`>= 100%` 跟"用得比较多"是两回事，前者是现在发不出请求、必须换号或等重置。判据用 `>= 100` 而不是"接近 100"——这个数字是官方 statusline 直接给的，打满时就是整 100，不去猜 99.x 算不算满。

  展示层跟着改口径：状态栏、账号行标签显示 `governing`（更坏的那个）窗口的数字，是 7d 时带 `7d ` 前缀说明换了口径；摘要行两个窗口一视同仁地带上重置倒计时（7d 以前只印一个光秃秃的百分比，`7d 100%` 和 `7d 98%` 长得几乎一样）；打满的窗口在菜单和账号窗口里补一个 `LIMIT` 标记。

**3. token 轮换的丢失窗口取决于"你多久打开一次菜单"。** `reconcileCurrentAccount()` 只在展开下拉菜单和打开账号管理窗口时调用，调度 tick 从不调。Claude Code 自己轮换 token 之后（refresh_token 是一次性的，换过就作废），我们只有在用户碰菜单时才会把新凭据 `resyncIfNeeded` 进 vault；中间这段时间 vault 存的是上一代凭据，这时候切到别的账号再切回来，写回官方 item 的就是一份**已经被消费掉的 refresh_token**，Claude Code 只能报 `Login expired · Please run /login`。

  现在 tick 每 10 分钟也跑一次，但带 `allowProbe: false`：**只做本地 Keychain 读比对，一个请求都不发**。README 承诺身份探针"永远不会按固定周期触发"，从 tick 里放开探针会直接违背这条。本地对不上时什么都不做——既不探测也不置空，把判断留给下一次用户主动打开菜单：refresh_token 刚被完整轮换过的当前账号在这里必然"对不上"，据此置空只会让菜单栏无缘无故变成"没有当前账号"，比保留上一次已知结论更糟。读不到官方 item（钥匙串锁着、授权被拒）同理，tick 上不据此置空，**而且会自锁**：`extractCurrentSession` 把所有失败都收成同一个 `.probeFailed`，本地分不出"item 不存在"和"钥匙串授权被拒/被取消"——后者要是每 10 分钟无人值守地重试一次，用户看到的就是每 10 分钟自己蹦出来一个钥匙串授权框，那观感跟恶意软件没区别。所以 tick 一失败就停手，直到某次用户主动打开菜单触发的 reconcile 读成功才解锁（退化成改动前的行为，不会更糟）。

  **这只是收窄不是根治**：丢失窗口从"你多久开一次菜单"压到 10 分钟，但切走之后仍在运行的旧会话再刷新一次，照样会覆盖掉官方 item。真正的根治是主动续期（自己 POST token 端点，或者委托官方 CLI 去刷），两条都触及 PRODUCT.md/README 写死的边界，属于产品决策，没有单方面做——见 §5。

**4. 删账号不清用量缓存。** `removeAccount` 清了账号库和凭据 item，但 `usage_cache.json` 里那条留着（真机上就攒下了一条已删账号的孤儿记录）。现在删号时连带 `UsageService.forget` + `AppScheduler.forget`（内存镜像和状态结论），启动时再按账号库 `pruneCache` 对一遍，收拾历史遗留。

**5. "reset 的时候是什么时候？"**（同一次真机追问）：窗口跨过自己的重置时刻后，界面只说 `reset — awaiting fresh data`，不说是**什么时候**重置的——而那个时刻一直躺在缓存的 `resetsAt` 里，只是从没印出来过（`resetText` 只处理未来时刻，过去的一律返回 nil）。现在补了两个纯展示 helper：`MenuController.elapsedText`（"2h10m"）和 `momentText`（当天印 `14:10`，跨天印 `8/22 04:20`——一条 83 小时前重置的记录光印 "04:20" 是误导）。账号行用 `reset 2h10m ago`（不用钟点：`reset 14:10` 会被读成"14:10 才重置"），子菜单和账号窗口两个都给：`5h reset 2h10m ago (14:10) — awaiting fresh data`。

**6. 到点提醒**（`ResetNotifier.swift`，同一次追问的后半句"reset 后是否自动恢复 提醒"）：菜单栏图标只反映**当前**账号，而被限流的往往恰恰是你刚切走的那个——它什么时候恢复，界面上没有任何地方会主动告诉你。现在按已知的 `resetsAt` 给系统排一条本地通知，**零网络请求**（`fireAt` 全部来自已经拿到的数据，投递交给系统）。

  - **排哪些**：打满的窗口（任何长度）+ 吃紧的 7d。5h 吃紧不排——它 5 小时内自己就回来了，而且 5h 吃紧通常意味着你正开着那个账号在用；每个账号每 5 小时来一条通知是噪音不是信息。
  - **幂等**：identifier 是 `reset|账号|窗口|resetsAt` 三元组，每次分类之后无脑重排一遍也不会堆积；窗口翻篇（`resetsAt` 变了）才算新的一条，旧的因为不在期望集合里被撤掉。已经过去的重置时刻不排——系统会当场投递，等于每次刷新弹一条陈年旧账。
  - **权限只在真的有东西要排时才要**：没有理由在用户还没有任何吃紧账号的时候先弹一个授权框。而且每次都问系统要**当前**授权状态（`getNotificationSettings`，本身不弹任何东西），不缓存一次性布尔值——用户完全可能先拒绝、之后又在系统设置里打开，缓存 false 会让这个功能在整个进程生命周期里永久失效且毫无迹象。
  - **用日历触发器，不用 `UNTimeIntervalNotificationTrigger`**：后者相对"排程那一刻"计时，机器睡眠期间不推进——一条 44 小时后的提醒，中间合盖睡 8 小时就晚 8 小时才弹。我们要的是一个确定的钟点。
  - **一个快照都没有时什么都不做**：`sync` 收一个 `hasInputs`，区分"算过了、确实没有够格的窗口"（该撤就撤）和"这轮根本没算"（刚启动镜像还空着、账号库读失败）。不区分的话，任何一次空转都会把其它账号仍然有效的提醒一起撤掉，而这恰恰是最常走的那条路。
  - **`Bundle.main.bundleIdentifier` 为 nil 时整个模块短路**：`UNUserNotificationCenter.current()` 在没有 bundle 的进程里是直接崩，不是抛错——`swift run` 跑裸二进制和单测进程都属于这种情况。
  - 通知只能说"这个窗口应该已经重置了"，**不能说"现在 0%"**：重置后的真实用量我们照样不知道（非当前账号没有数据源），不编。

回归护栏：`Tests/CoreTests/SchedulerTests.swift` 的 `LongWindowClassificationTests`（7d 参与判定、5h 重置不赦免 7d、governing 选窗）、`StatuslineUsageReaderTests` 的捕获归属四例、`VaultFileTests`（老账号库缺 `lastCredentialChangeAt` 键必须照常解码——解不出来会走 `readVaultFile` 的损坏分支，把用户整个账号库改名成 `.corrupted`）、`ResetAlertTests`（排程口径七例）、`MenuFormattingTests` 里新增的三条时间文案。

## 3. 数据流：一次典型使用周期

```
① 安装 → LaunchAgent 自启动（scripts/install-agent.sh 生成 plist，RunAtLoad + KeepAlive）
② 在 Claude Code 里登录账号 A → 菜单「Import Current Session」→ 读 Keychain → 探测身份 → 入 accounts.json，置为当前
③ 登录账号 B → 同样导入 → 账号库两条记录
④ app-scheduler 每 10 分钟（或手动 Refresh Now）并发查两个账号的 usage-service
      → 当前账号（A）：先看 statusline_usage.json 是否新鲜，命中则零请求直接用；否则回落 API
      → 非当前账号（B）：直接查 GET /api/oauth/usage → 解析 → 写 usage_cache.json
      → app-scheduler 更新内存镜像 + 状态分类 + 广播 ActiveState
⑤ 状态栏文字显示当前账号（A）5h 用量百分比（如 "C 37%"）；下拉面板展示两个账号各自的 5h/7d 用量条 + 重置倒计时
⑥ A 用量吃紧（状态栏变成 "C 82%!"）→ 用户点「Switch to this account」切到 B
      → AccountCredentials 从 AccountSecretStore 读出 B 的凭据 → Keychain read-modify-write 官方 item（保留 mcpOAuth）
      → 状态栏短暂显示 "C ···"（operating），完成后按 B 的用量文字更新
⑦ 用户在 Claude Code 里开新会话 → 生效为账号 B（旧会话仍用旧凭据，直到重启/新开会话）
⑧ 用户随时可从菜单「Manage Accounts...」打开主窗口，看全部账号列表、删除不用的账号（当前活跃账号不可删）
```

## 4. 与 PRODUCT.md 产品边界的对照

| PRODUCT.md 边界 | 实现落地 |
|:---|:---|
| 不伪造客户端指纹 / 不模拟官方请求头 | `usage-service` 现在**没有任何一处**会发起真实 HTTP 请求（见 §2.2 变更说明），这条边界连"如何伪装请求头"都无从谈起。唯一保留的网络调用是导入时的一次性 `GET /api/oauth/profile`（`ProfileProbe`），走 `Authorization: Bearer`，无 axios/x-stainless/UA 伪装。OAuth 带外导入（唯一贴近这条线的实现）已整体删除。 |
| 切换纯本地、零网络请求 | `applySwitch` 全程只有 `security` 子进程读写，无一次 HTTP 调用。 |
| 查询低频被动 + 本地缓存 + 失败降级 | 已从"低频轮询"进一步收紧为**零请求轮询**：`app-scheduler` 仍按 600s 一轮 tick，但每一轮做的事全部是本地操作（statusline 读取 + 缓存兜底 + Keychain 校正），不再有真实网络调用可言，自然也没有失败率、退避是否生效这类问题需要担心——真机验证过原先的轮询设计在开发期高频重启下把 Anthropic 接口打到 429，促成了这次收紧。 |
| 不做批量自动刷新 token / kick 类自动化 | 代码里没有任何 token 刷新请求；`InFlight` 只做去重不做重试放大。 |
| 凭据仅本地存储，0600 权限 | `accounts.json`（0600，纯元数据不含凭据）、`usage_cache.json`（0600），目录 0700；access/refresh token 只存本程序自己名下的 Keychain item（`AccountSecretStore`），经 `security -i` stdin，不入 argv、不写日志、不落任何文件。 |
| 不做字段级修改 mcpOAuth 等 sibling | `readModifyWriteClaudeAiOauth` 只替换 `claudeAiOauth` 键，其余整体保留。 |
| 不支持 `ANTHROPIC_API_KEY` 模式 | 代码里无该环境变量的读取路径，`AccountSecret` 结构体只有 access/refresh token 字段。 |

## 5. 已知限制 / 有意不做的事

- **非当前账号的用量数字会冻结**（§2.2 变更的直接代价）：删除真实 usage 请求之后，任何时刻只有"当前活跃账号"能拿到新鲜数字（来自 statusline），其余账号只能看到它们最后一次是当前账号时留下的旧快照，可能是几天前的。这是用户在"多账号实时可见"与"零请求"之间明确选择零请求的结果，不是疏漏；想看某个账号的最新用量，唯一办法是切到它。
- **`needsReauth` 现在只能被清除、不会再被设置**：早期还会在真实 401 时把这个标记置上，现在没有任何真实请求能触发 401 了，这条判定路径已随之删除（`AccountCredentials.markNeedsReauth` 整个方法已移除）。`needsReauth` 只可能被 `reconcileCurrentAccount`/`resyncIfNeeded` 在本地发现 Keychain 里 token 变了时清掉，永远不会再被置上——即便某个账号的 refresh_token 已经在服务端被吊销，界面也不会主动告诉你，只会在你切换到它、Claude Code 自己因为收到 401 而要求你重新登录时才会发现。
- **不做主动续期，切到闲置太久的账号仍可能被要求重新登录**（§2.6 第 3 条的残留部分）：这个 app 从不调用 OAuth token 端点。vault 里存的是"上一次 reconcile 时刻"的凭据快照，而 Claude Code 会在进程外持续轮换 token（refresh_token 一次性，换过即废）。tick 每 10 分钟做一次本地同步把丢失窗口收窄了，但切走之后仍在运行的旧会话再刷新一次，照样会让我们手里那份变成废票——切回去时 Claude Code 就报 `Login expired · Please run /login`。此时的正常做法是照常 `/login`，然后点一次「Import Current Session」，app 会通过身份探针把它认领回同一个账号（不会多出一条重复账号）。
  参考实现里两条路都有人走：`claude-swap` 直接 POST `platform.claude.com/v1/oauth/token`（官方 client_id、`invalid_grant` 即隔离该账号、切换前先"freshen"目标凭据、写入时持有 Claude Code 自己的凭据锁避免与刷新交错）；`CodexBar` 的 Claude 路径是"委托刷新"，不自己发 token 请求，而是唤起 `claude` CLI 让官方客户端自己去刷、再观察钥匙串有没有变。前者违背 README 明写的"不重实现 OAuth 协议 / 不做自动批量刷新"，后者不伪造任何东西但只救得了**当前账号**（要覆盖闲置账号得"切过去→touch→切回来"，反复改动 live keychain 还会跟正在跑的会话抢）。两条都是产品边界决策，等你定。
- **`AccountSecret` 里的 `expiresAt` 不做本地过期主动踢出**：这个时间戳是导入时刻的快照，而 Keychain 里的 token 会被 Claude Code 在进程外持续刷新，本地快照很快就是错的；用它做过期判断会误杀仍然有效的账号。
- **`autoSwitchEnabled`/`autoSwitchThreshold` 是 V2 预留 gate，MVP 恒为 `false`**：不会自动切号，用量吃紧只影响状态栏文字加 `!`，切换动作必须用户手动点。
- **通知只覆盖"窗口该重置了"，不覆盖"你快用完了"**（§2.6 第 6 条）：现在会在打满的窗口 / 吃紧的 7d 到达 `resetsAt` 时弹一条本地通知，但**没有**"用到 80% 了"这类事前提醒——那需要对非当前账号做持续监测，而非当前账号本来就没有数据源。用量吃紧仍然只能靠状态栏的 `!`/`!!` 后缀，或展开菜单看那条 `↻ Xh Ym` 倒计时。
- **`xspec/xf/modules/spec.md` 的 27 条 AC 未逐条勾选**：多数是行为级验收标准（需要真机操作 Claude Code + 观察菜单），当前只有纯逻辑单元测试覆盖，勾选需要真机走查，不在本轮范围内。
- **statusline 数据源已全链路接通**：`scripts/statusline-probe.sh` 已接入 `~/.claude/statusline-command.sh`（见 §2.2），当前账号在 Claude Code 里正常对话后会自然产生新鲜捕获。仍然存在的限制：只覆盖**当前活跃账号**（statusline payload 本身没有账号标识，见架构限制）；只对 Claude.ai Pro/Max 订阅生效，且要等本次会话第一次 API 响应之后才会出现 `rate_limits` 字段（免费版或全新会话在此之前统计信息本来就不存在，不是接入出了问题）。
- **「Token Reset」显示需求仍待澄清**：还没有给出具体定义，尚未实现，等你说明后再评估落地方式。

## 6. 构建 / 测试 / 打包

```bash
swift build                 # Debug 构建
./scripts/test.sh           # swift-testing 单测（本机仅 CLT，需要三组 framework flag，脚本已封装）
./scripts/package.sh        # Release 构建 + 组装 .app（ad-hoc 签名）
./scripts/install-agent.sh  # 生成 LaunchAgent plist 并 bootstrap，登录自启动
./scripts/uninstall-agent.sh
```

当前状态：`swift build`（debug + release）0 警告 0 错误；`./scripts/package.sh` 打包正常；`./scripts/test.sh` 43 个测试、8 个 suite 全部通过（新增 `StatuslineUsageReaderTests`、`ProfileProbeTests`、`WindowStalenessTests`），均为纯逻辑单测，不依赖真实网络或 Keychain——`AccountSecretStore`/`AccountWindowController` 涉及真实 Keychain 写入和 AppKit 窗口渲染，没有自动化测试覆盖，需要真机手动验证。

## 7. 文件地图

```
Sources/AccountCredentials/
  AccountCredentials.swift   # actor：账号库编排、导入、切换、删除、身份解析
  AccountSecretStore.swift   # 本程序自己名下的 Keychain 凭据存储（新增）
  KeychainAccessActor.swift  # actor：extractCurrentSession / readModifyWriteClaudeAiOauth（操作官方 item）
  KeychainStore.swift        # security 子进程封装（读/写/删/超时看门狗），service+account 可参数化
  ProfileProbe.swift         # GET /api/oauth/profile
  VaultIO.swift               # accounts.json 读写、路径、权限
  Models.swift                 # Account（元数据，无凭据）/Profile/AccountStatus + 各错误枚举

Sources/UsageService/
  UsageService.swift          # actor：fetchUsage 编排（statusline 优先 + 本地缓存兜底，无真实请求）
  UsageApiClient.swift        # 纯解析工具（parseSnapshot/parseWindow），不持有 URLSession
  StatuslineUsageReader.swift  # 读 statusline_usage.json + 新鲜度判定（新增）
  UsageCache.swift             # usage_cache.json 读写
  UsageModels.swift            # Window/UsageSnapshot/UsageResult/UsageResultStatus
  InFlight.swift                # 同账号并发去重表

Sources/AppScheduler/
  SchedulerEngine.swift        # actor AppScheduler：tick 循环、退避记账、状态广播
  AppSchedulerFacade.swift     # 跨 actor 门面，暴露给 @MainActor
  BackoffTracker.swift          # 指数退避算法与状态表
  StateClassifier.swift         # 阈值分类
  SchedulerModels.swift          # UsageState/ActiveState/BackoffEntry
  Config.swift                    # UserDefaults 配置项

Sources/MenuUI/
  MenuController.swift          # 菜单构建、Settings 子菜单、纯函数格式化器
  StatusItemController.swift    # 状态栏文字（不再是色块图标）
  AccountWindowController.swift  # 账号管理主窗口：卡片式列表 + 切换 + 删除，完全手算 NSRect 布局

Sources/App/
  Entry.swift                   # @main 启动编排 + SIGTERM 处理
  AppCoordinator.swift           # @MainActor 胶水层
  AppDelegate.swift               # NSApplicationDelegate（仅持有 coordinator）

Tests/CoreTests/
  UsageParsingTests.swift        # 字段容错解析、量纲、epoch 归一化
  SchedulerTests.swift            # 退避算法、记账口径、状态分类
  MenuFormattingTests.swift       # 纯函数格式化器
  StatuslineUsageReaderTests.swift # statusline 新鲜度判定边界
  ProfileProbeTests.swift          # profile 字段容错解析（新增）

scripts/
  test.sh / package.sh / install-agent.sh / uninstall-agent.sh / statusline-probe.sh
```
