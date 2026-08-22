---
title: "课题 1（深研究）：Keychain 读写方式选型"
module_type: native-app
status: final
date: "2026-08-20"
---

# 课题 1（深研究）：Keychain 读写方式选型

> **结论先行（推荐）：** 采用路径 (b) —— 通过 `Process` 子进程调用 Apple 签名的
> `/usr/bin/security`，且**写入走 `security -i` 的 stdin**（token 不进 argv）；读写一律
> **read-modify-write 整体替换**，保留 `mcpOAuth` 等 sibling。
> 理由：本机为无 Xcode、无代码签名的 SwiftPM 自建二进制，`Security.framework` 直连会因
> 每次重新 build 改变 ad-hoc 签名而**反复弹授权框**；而 `/usr/bin/security` 是 Apple 稳定
> 代码签名二进制，对同一 keychain item 的「Always Allow」**授权一次永久生效**，且写入不会
> 改 ACL、不弹框。该结论与开源项目 clauth 在生产中的实测与选型一致。

---

## 1. 背景与目标 item 结构

Claude Code 在 macOS 上把 OAuth 登录存在**登录 Keychain**的一个 generic-password item 里：

| 属性 | 值 |
|:--- | :--- |
| item class | `generic password` |
| service | `Claude Code-credentials`（裸 `claude` 进程；若设了 `CLAUDE_CONFIG_DIR`，CC 会用带后缀的 `Claude Code-credentials-<sha256(dir)[0:8]>`，本工具目标是不带后缀的主 item） |
| account | OS 登录用户名（`$USER`/`$LOGNAME`） |
| password(data) | 一段 JSON 对象，顶层键含 `claudeAiOauth`（`accessToken`/`refreshToken`/`expiresAt`/`refreshTokenExpiresAt`/`scopes`/`subscriptionType`/`rateLimitTier` 等），并**与 sibling 共存**：`mcpOAuth`（各 MCP server 的登录，不属于任何 Claude 账号）以及若干账号级 key |

> 关键事实：CC 只存**一个** item，`claudeAiOauth` 与 `mcpOAuth` 等 sibling **共用同一个 JSON blob**。
> 因此任何「整体替换」写法都会同时覆盖 sibling —— 这直接决定了必须 read-modify-write（见 §4）。

证据：clauth `src/keychain.rs` 模块注释（仓库 `uwuclxdy/clauth`，分支 `mommy`，实测日期 2026-08-12）明确写道：
"CC keeps ONE item holding ONE JSON object: the login `claudeAiOauth` beside `mcpOAuth` … `add-generic-password -U` replaces that whole object, so a write serializing the login alone signed the operator out of every MCP server on every switch."

---

## 2. 两条候选路径

### 路径 (a)：Security.framework 直连（SecItemCopyMatching / SecItemAdd / SecItemUpdate）

Swift 直接 `import Security`，用 C API：

- 查：`SecItemCopyMatching` with `kSecClass=kSecClassGenericPassword`、`kSecAttrService`、`kSecAttrAccount`、`kSecReturnData=true`。
- 增/改：`SecItemAdd`（带 `kSecValueData`）；已存在则 `SecItemUpdate` 或先 `SecItemDelete` 再 `SecItemAdd`。
- 删：`SecItemDelete`。

优点：无子进程开销、API 类型安全、可在同一进程内做并发与错误处理。`SecItemAdd` 文档（Apple，macOS 10.6+）注明它在调用线程阻塞，建议放后台队列。

### 路径 (b)：`/usr/bin/security` 子进程

通过 `Foundation.Process` 调用系统自带 CLI：

- 查：`security find-generic-password -s <service> -a <account> -w`（`-w` 只打印 password 即 JSON）。
- 增/改：`security add-generic-password -U -s <service> -a <account> -w <json>`（`-U` 已存在则原地更新）。**推荐经 `security -i` 从 stdin 投递命令行**，使 token 不进 argv（见 §5）。
- 删：`security delete-generic-password -s <service> -a <account>`。
- 退出码：`44` = `errSecItemNotFound`（item 不存在），非 0/非 44 视为错误。

优点：访问 Keychain 的是 **Apple 代码签名**的 `security` 进程，授权绑定稳定；不依赖本进程签名。

---

## 3. 关键差异：无代码签名下的授权弹窗行为（决定性因素）

macOS 登录 Keychain 的 generic-password item 默认带 **ACL（访问控制列表 / 信任应用列表）**。
当一个进程读取 item 时，系统检查 item 的 ACL 是否包含该调用方；不包含则弹授权框
（"xxx wants to use the 'Claude Code-credentials' keychain. Always Allow / Deny / Allow"）。
**"Always Allow" 会把调用方加入 item 的 ACL 并持久化**，而调用方的身份由**代码签名**标识。

CC 自己创建的 item 其 ACL 形如 `-T /usr/bin/false`（即默认拒绝任何 app），所以**首次读取必弹框**。

| 维度 | (a) Security.framework 直连 | (b) `/usr/bin/security` 子进程 |
|:--- | :--- | :--- |
| 调用方身份 | **本工具二进制**（无 Xcode → 无 Developer ID 签名，仅 ad-hoc / 无签名） | **`/usr/bin/security`**（Apple 稳定代码签名） |
| 首次读 | 弹框 | 弹框 |
| 「Always Allow」后是否永久 | **否**：重新 `swift build` 改变 ad-hoc 签名（cdhash），ACL 记录不再匹配 → **下次又弹**。开发期每次 build 都弹，体验不可用 | **是**：`security` 的 Apple 签名稳定，授权与其 cdhash 绑定，**不受本工具 rebuild 影响**，授权一次长期有效 |
| 写是否弹框 | 同上 | **不弹**：写入只要求 Keychain 处于解锁状态，不检查目标 item 的信任列表；实测对 CC 独占 ACL 的 item 静默写入 |
| 是否改 ACL | — | `add-generic-password -U` **不改写 ACL**，所以读侧的「一次性授权」仍然必要且独立 |

权威证据（clauth `src/keychain.rs` 模块注释，实测 2026-08-12）：

> "The read costs ONE access prompt, ever. macOS gates a read on the ITEM's own ACL and binds the grant
> to the CALLING binary, so an 'Always Allow' against Apple's stable, code-signed `/usr/bin/security`
> sticks permanently, where a grant against clauth's own `cargo build` binary would die at the next
> rebuild under its changed ad-hoc signature. That is why this shells out instead of linking
> `security-framework` (CCSwitcher's approach), and it is now load-bearing for reads as well as writes."

clauth 同时比较了同类工具 CCSwitcher（走 `security-framework` 直连）—— 这正是路径 (a)，在签名稳定
的 .app bundle 里可行；但**我们无 Xcode、无签名**，CCSwitcher 的方案对我们不适用。

> 诚实的边界说明：clauth 的「永久生效」实测是针对一个一次性 item（ACL 形如 `-T /usr/bin/false`）：
> 首次 `find-generic-password` 弹框、第二次静默。对 CC 真实 item 的「永久」是从 per-item ACL 模型
> 推得而非直接观测；但因授权是 per-item 且绑定 `security` 的稳定签名，结论稳健。**这一点是本研究
> 唯一非直接观测的推断**，落地时建议做一次真机验证（见 §7）。

---

## 4. `add-generic-password -U` 对 ACL 与 sibling 的影响 / read-modify-write

- **ACL**：`-U` 更新 password 数据，**不重建 ACL**（证据同上："It also does not re-ACL the item"）。
  所以写操作本身不会改变谁能读、也不会触发新的授权框；读侧一次性授权独立保留。
- **sibling 字段**：`-U` **整体替换** item 的 data。若只把新的 `claudeAiOauth` 序列化写进去，
  会**丢掉 `mcpOAuth` 等 sibling**，后果是把用户从所有 MCP server 的登录里踢出。因此**必须
  read-modify-write**：
  1. 读出现有完整 blob（JSON 对象）；
  2. 合并：本工具只替换 `claudeAiOauth`（以及账号级 key），**保留 `mcpOAuth` 等账号无关 sibling**；
  3. 把合并后的完整对象序列化写回。
- 读失败时（Keychain 锁定 / headless ssh 下 `errSecInteractionNotAllowed` / 授权框无人应答）：
  clauth 的策略是**降级为只写 login**（牺牲 sibling 以保证切换落地）。本工具可参考，但需对用户
  明确告警「未能保留 MCP 登录，可能需要重新登录 MCP server」。

授予合并规则（借鉴 clauth 的 `Keep` 区分，本工具简化为两种场景）：

| 场景 | 合并策略 |
|:--- | :--- |
| **切换账号**写生效凭据 | 只带过账号无关 sibling（`mcpOAuth` 等），丢弃旧账号的账号级 key，避免错账号残留 |
| **当前账号 token 刷新**回写 | 保留全部 sibling（同账号，不会有错账号问题） |

> 与 spec §4 边界一致：「切换时不单独编辑 MCP server 额外登录项，仅整体读取/替换，不做字段级修改」。

---

## 5. 推荐实现：命令/API 片段（Swift）

常量：

```swift
import Foundation

enum ClaudeKC {
    static let securityBin = "/usr/bin/security"   // 绝对路径，防 PATH 劫持
    static let service = "Claude Code-credentials"
    // account = ProcessInfo.processInfo.environment["USER"] ?? "claude-code-user"
    static let itemNotFound: Int32 = 44            // errSecIdentityNotFound(-25300) 在 security(1) 的退出码
}
```

读（argv 形式安全，因为读不泄露 token；但读结果含 token，勿入日志）：

```swift
// security find-generic-password -s <svc> -a <acct> -w
let p = Process()
p.executableURL = URL(fileURLWithPath: ClaudeKC.securityBin)
p.arguments = ["find-generic-password", "-s", svc, "-a", acct, "-w"]
let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
try p.run(); p.waitUntilExit()
guard p.terminationStatus == 0 else {
    if p.terminationStatus == ClaudeKC.itemNotFound { return nil } // item 不存在
    throw KCError.readFailed(status: p.terminationStatus)
}
let data = pipe.fileHandleForReading.readDataToEndOfFile()
// data 是 JSON（末尾带换行），解析为 [String: Any]
```

写（**必须经 `security -i` stdin**，token 不进 argv/process table/EDR exec 日志）：

```swift
// 把合并后的完整 JSON 对象序列化为 jsonStr，然后：
//   add-generic-password -U -s <svc> -a <acct> -w "<quoted-json>"
// 经 `security -i` 的行协议投递；行内值用 "..." 包裹，\ -> \\，" -> \"，拒绝内嵌换行。
func kcQuote(_ s: String) -> String { // 行协议转义
    precondition(!s.contains("\n") && !s.contains("\r"))
    return "\""+s.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")+"\""
}
let line = "add-generic-password -U -s \(kcQuote(svc)) -a \(kcQuote(acct)) -w \(kcQuote(jsonStr))\n"
let p = Process()
p.executableURL = URL(fileURLWithPath: ClaudeKC.securityBin)
p.arguments = ["-i"]
let stdin = Pipe(); p.standardInput = stdin
p.standardOutput = Pipe(); p.standardError = Pipe()
try p.run()
stdin.fileHandleForWriting.write(Data(line.utf8))
stdin.fileHandleForWriting.closeFile()   // EOF 触发执行
p.waitUntilExit()
guard p.terminationStatus == 0 else { throw KCError.writeFailed(status: p.terminationStatus) }
```

删（登出当前账号且无 sibling 需保留时）：

```swift
// security delete-generic-password -s <svc> -a <acct>   // 退出码 44 视为已不存在=成功
```

要点：
- **不要用 `-w`（无值形态）交互式输密码**：`security` 的无值 `-w` 走 `readpassphrase` 读** controlling tty**，管道喂不进去；只能用上面带值的 `-i` 行协议。
- 设 **per-call 超时**（clauth 用 10s）：卡住的授权框 / 锁定 keychain 不能无限挂住调用线程；超时则 kill 子进程并按「读失败→降级只写」或「写失败→回滚并报错」处理。
- 写在后台线程执行（`SecItemAdd` 同理会阻塞；`Process.waitUntilExit` 阻塞）。
- service 命名：若将来支持 `CLAUDE_CONFIG_DIR` 隔离会话，要用 `Claude Code-credentials-<sha256(dir)[0:8]>`；MVP 只处理主 item。

---

## 6. 性能

clauth 实测 (`mac-6`, 2026-08-12)：`add-generic-password -U` ≈ 22–29 ms；`find-generic-password -w` ≈ 18–19 ms。
一次「切换」= 1 读 + 1 写 ≈ 40–60 ms，远低于 spec NFR-01 的 0.5s 预算。授权弹窗（仅首次读）是人工交互，
不计入性能预算。

---

## 7. 风险点与缓解

| 风险 | 说明 | 缓解 |
|:--- | :--- | :--- |
| 首次读弹框，用户困惑 | CC item ACL 默认拒所有 app，首次 `find-generic-password` 必弹授权框 | UI 引导提示「macOS 会弹一次授权，请选 Always Allow，之后不再弹」；明确这是 macOS 行为非工具 bug |
| 授权「永久」未在 CC 真实 item 直接观测 | 仅有 per-item ACL 模型推断 | 落地后真机验证：首次 Always Allow 后，重启本工具/重 build 后再次读，确认不重弹；若异常则退化为提示用户每次允许 |
| read-modify-write 写失败致半替换 | 写失败时生效凭据可能已变 | 切换前把旧 blob 备份到内存/账号库；写失败回滚（spec EC-02），不产生半替换 |
| 读失败（headless/锁屏）丢 sibling | `errSecInteractionNotAllowed` 等 | 降级为只写 login 并告警「MCP 登录可能丢失，需重新登录」；GUI 常驻场景一般 keychain 已解锁，风险低 |
| token 进 argv 泄露 | argv 同 UID 可读、且进 EDR exec 日志 | 强制走 `security -i` stdin；代码 review 禁止带值 argv 形态 |
| 多 `CLAUDE_CONFIG_DIR` 命名空间 | CC 用带后缀 service | MVP 仅主 item；文档记录命名规则以备 V2 |
| 无 Xcode 无法做 .app/codesign | 自签/无签二进制正是选 (b) 的原因 | 选 (b) 规避；不尝试 codesign |

---

## 8. 与 Security.framework 的取舍总结

| 选择方 | 方案 | 是否适合我们 |
|:--- | :--- | :--- |
| clauth（Rust，cargo 自建二进制，无稳定签名） | `/usr/bin/security` 子进程 | ✅ 与我们处境相同 → 同选 |
| CCSwitcher（macOS .app bundle，有签名） | `security-framework` 直连 | ❌ 我们无 Xcode 无签名，不适用 |
| 本工具（SwiftPM 自建二进制，无签名） | `/usr/bin/security` 子进程 | ✅ 推荐 |

**最终推荐**：路径 (b)，`security -i` stdin 投递写入，全程 read-modify-write 保留 `mcpOAuth`，per-call
超时 + 失败降级/回滚。读侧一次性授权提示纳入首启引导。
