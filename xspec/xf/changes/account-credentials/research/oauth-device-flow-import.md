---
title: "课题 2（深研究）：OAuth 登录流程导入新账号"
module_type: native-app
status: final
date: "2026-08-20"
---

# 课题 2（深研究）：OAuth 登录流程导入新账号

> **结论先行（推荐）：** 在不登出当前账号、不改动现有 Keychain 的前提下，由本工具触发一次
> **OAuth 2.0 PKCE 授权码流程（RFC 8252 loopback 回调）** 捕获新账号的 access/refresh token，
> 存入本地账号库。**该登录流程不需要伪造任何客户端请求头**——授权端与 token 端只带 PKCE 挑战
> + state + 一次性 code + 公开 client_id（无 client_secret），用普通 UA + 标准参数即可走通。
> 第一个账号与后续账号走同一流程；唯一可选差异是首账号可额外提供「从当前 CC 会话导入」的快捷路径。
> 已由开源项目 clauth 在生产中跑通，且 `claude.com/cai/oauth/authorize` + `platform.claude.com/v1/oauth/token`
> 的端点/参数来自 Claude Code 自身逆向与 clauth 实现，可信度高。

---

## 1. 纠正前提：不是 device flow，是 PKCE 授权码流程（loopback）

任务描述称「device flow / 在浏览器打开 claude.ai/ck/<code>」。经多源核对，Claude Code（v2.1.x，截至 2026-08）
的登录是 **OAuth 2.0 Authorization Code Flow + PKCE（RFC 7636），使用 RFC 8252 loopback 重定向**，
**不是** RFC 8628 device authorization grant。

证据：
- 逆向项目 `Kuberwastaken/claude-code` 的 `src-rust/crates/core/src/oauth_config.rs`：官方
  `build_auth_url` 拼出的 URL 形如
  `.../oauth/authorize?code=true&client_id=...&response_type=code&redirect_uri=http://localhost:<port>/callback&scope=...&code_challenge=...&code_challenge_method=S256&state=...`
  —— 这是授权码 + PKCE，redirect_uri 是 **localhost loopback**，不是 device 端点。
- clauth `src/oauth_login.rs` 注释明确："Reproduces the Claude Code `/login` PKCE + RFC 8252 loopback flow"。
- clauth `SECURITY.md` 网络活动表：登录交互只会命中 `claude.com/cai/oauth/authorize`（授权）与
  `platform.claude.com/v1/oauth/token`（换码/刷新），**无 device_code/user_code 端点**。

> 关于「claude.ai/ck/<code>」/「手动粘码」：官方确有一段**手动回退模式**（`manual_redirect_url =
> https://platform.claude.com/oauth/code/callback`，用户手动粘贴 code 回 terminal），它在 UX 上
> 类似 device flow，但协议仍是授权码流程（非 `urn:ietf:params:oauth:grant-type:device_code`）。
> 本工具 MVP 用 loopback 自动回调即可；manual 模式仅作为无 GUI/无浏览器环境时的备选，不在 P0。

---

## 2. 完整流程步骤（可直接落地）

参考 clauth `oauth_login.rs::login_with` + `oauth_config.rs::build_auth_url`：

### 步骤 0：准备常量

| 项 | 值 | 来源 |
|:--- | :--- | :--- |
| `client_id` | `9d1c250a-e61b-44d9-88ed-5944d1962f5e` | Claude Code 公开 OAuth 客户端 ID（**公开**，非 secret，固化在官方分发物里） |
| authorize URL | `https://claude.com/cai/oauth/authorize` | 「cai」= claude.ai 路径，mint 出 claude.ai 订阅凭据；注意 `platform.claude.com/oauth/authorize` 是 Console/API 计费面，**不要**用于订阅登录 |
| token URL | `https://platform.claude.com/v1/oauth/token` | 授权码换 token 与 refresh 都在此 |
| redirect_uri | `http://localhost:<随机端口>/callback` | RFC 8252 loopback |
| scopes（6） | `org:create_api_key user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload` | 官方登录请求全集；实测 Pro/Max 实际授权 5 个（不含 `org:create_api_key`） |

### 步骤 1：生成 PKCE 与 state

- `code_verifier` = base64url-no-pad(32 随机字节)（43 字符，落在 RFC 7636 的 43–128 区间）。
- `code_challenge` = base64url-no-pad(SHA256(verifier))；method = `S256`。
- `state` = base64url-no-pad(32 随机字节)（CSRF 防护，回调必须核对）。

### 步骤 2：绑 loopback 监听

在 `127.0.0.1` 上随机端口监听 TCP（Swift 用 `Network.NWListener` 或 BSD socket；无需代码签名）。
`redirect_uri = http://localhost:<port>/callback`。

### 步骤 3：拼授权 URL 并开浏览器

```
https://claude.com/cai/oauth/authorize
  ?code=true
  &client_id=9d1c250a-e61b-44d9-88ed-5944d1962f5e
  &response_type=code
  &redirect_uri=http://localhost:<port>/callback
  &scope=org:create_api_key+user:profile+user:inference+user:sessions:claude_code+user:mcp_servers+user:file_upload
  &code_challenge=<challenge>
  &code_challenge_method=S256
  &state=<state>
```

要点：
- `scope` 分隔符按官方 wire-parity 用 `+`（不是 `%20`）；scope token 内的 `:` 编码成 `%3A`。
- 用 `NSWorkspace.shared.open(url)` 或 `/usr/bin/open` 打开默认浏览器（macOS 无需签名）。
- 开浏览器是 best-effort；失败时把 URL 显示给用户手动打开。

### 步骤 4：接 loopback 回调

浏览器授权后 302 回 `http://localhost:<port>/callback?code=<authcode>&state=<state>`。
本地服务：
- 校验 `state` 与步骤 1 一致（不一致=CSRF，立即中止）。
- 取 `code`；可选回一个最小 HTML「已登录，可关闭此页」并尝试 `window.close()`。
- 处理 `error` 参数（如 `access_denied`=用户拒绝；按 RFC 6749 §4.1.2.1 闭合集解析，**不要**把上游
  自由文本回显到 UI/日志，防注入）。
- 设总超时（clauth 用 180s）；超时则中止，账号库不变（满足 spec EC-01）。

### 步骤 5：换 token

POST `https://platform.claude.com/v1/oauth/token`，body 为 `application/x-www-form-urlencoded`：

| 字段 | 值 |
|:--- | :--- |
| `grant_type` | `authorization_code` |
| `code` | 步骤 4 的 authcode |
| `redirect_uri` | 与步骤 2 完全一致 |
| `client_id` | `9d1c250a-...` |
| `code_verifier` | 步骤 1 的 verifier |

成功返回（`TokenResponse`）：

```json
{ "access_token": "...", "token_type": "Bearer",
  "expires_in": 28800, "refresh_token": "...", "scope": "user:profile user:inference ..." }
```

记录：`accessToken`、`refreshToken`、`expiresAt = now + expires_in`、`scopes`（空格分词）。
`subscriptionType` 不在 token 响应里（CC 自行重推导），可留空待 usage 侧补。

### 步骤 6（可选）：探针验证 + 识别套餐/账号

GET `https://api.anthropic.com/api/oauth/profile`，`Authorization: Bearer <access_token>`，
拿 `email/display_name/account_id/subscription_tier`，既验证 token 可用，又标记套餐与账号身份。
失败不阻断导入（非致命）。

### 步骤 7：存入本地账号库（不碰 Keychain）

- **关键**：导入阶段**只写本地账号库（0600），不写 CC 的 Keychain item**，从而不打断当前账号、
  满足 spec FR-01 / 场景 2。新账号何时成为「生效凭据」取决于用户后续触发「切换」。
- 若是第一个账号且用户希望立即生效，导入后再调用一次「切换」把新账号写入 Keychain（此时才走
  课题 1 的 read-modify-write）。

---

## 3. 是否要求伪造客户端请求头？（核心安全校验）

**结论：登录流程不需要伪造任何请求头。** 明细：

| 请求 | 携带内容 | 是否需伪造头 |
|:--- | :--- | :--- |
| `claude.com/cai/oauth/authorize`（浏览器发起） | 无凭据；仅 PKCE challenge + state + 公开 client_id | ❌ 否，浏览器正常请求 |
| `platform.claude.com/v1/oauth/token`（换码） | 一次性 code + PKCE verifier + client_id（**无 client_secret**） | ❌ 否，标准 OAuth 表单 |
| refresh（如启用） | `grant_type=refresh_token` + refresh_token | ❌ 否，标准 OAuth |
| `api.anthropic.com/api/oauth/profile`（探针） | Bearer access_token | ❌ 否，clauth 仅带 Bearer |

依据：
- clauth `SECURITY.md` 明示 authorize「Carries: no credentials; a PKCE challenge + random state」、
  换码「Carries: the one-time auth code + PKCE verifier」——无伪装头。
- `client_id` 是 **公开 OAuth 客户端**（PKCE public client，无 secret），使用它属于使用官方公开标识符，
  **不构成「伪造客户端指纹 / 模拟官方请求头」**，落在 PRODUCT.md 安全边界内。
- clauth 用此流程在生产中成功 `clauth login`，是可走通的实证。

**必须如实说明的风险 / 范围边界**：逆向 `oauth_config.rs` 注释指出，Anthropic 的 API gate 对 **推理
调用** `/v1/messages` 要求模拟官方身份（`claude-cli/<ver> (external, cli)` UA、`anthropic-beta` flag 组、
`You are Claude Code…` system prompt 前缀、`cc_version` billing 头等），否则订阅 token 不被按订阅计费
受理。**但这只影响「推理」调用，与登录/导入无关**：
- 本模块（account-credentials）只做导入 + 切换，从不发推理请求 → 不受影响。
- usage 查询端点 `api.anthropic.com/api/oauth/usage` 属 usage-service 模块；clauth 以普通 Bearer 轮询成功，
  表明该 OAuth 端点无需模拟头（usage-service 研究再独立确认）；即便其将来要求，也是另一模块的课题，
  不回流阻塞本导入流程。
- 「不伪造」承诺下，导入流程没有走不通风险。

---

## 4. 第一个账号 vs 后续账号

| 维度 | 第一个账号 | 后续账号 |
|:--- | :--- | :--- |
| 登录流程 | 完全相同（PKCE 授权码 + loopback） | 完全相同 |
| 写入去向 | 本地账号库（空库 → 新增） | 本地账号库（追加） |
| 是否触 Keychain | 不触；导入后若要立即生效再「切换」 | 不触；保持当前账号生效（spec 场景 2） |
| 快捷路径（可选） | 可另提供「从当前 CC 会话导入」：读一次 CC 的 Keychain item（见课题 1，首次读会弹一次授权框），把现有 `claudeAiOauth` 存为账号库的首账号 | 不适用（当前生效账号已在库里） |

> 即「内置登录流程」对首/后续账号一致；首账号的「导入当前会话」只是体验优化，非必需。

---

## 5. 推荐实现路径（Swift，无 Xcode 可行）

1. `Network.NWListener` 绑 `127.0.0.1:0` 接收回调（或 `URLSession` 伺服一个极简 HTML）。
2. `CryptoKit` / `SecRandomCopyBytes` 生成 32 字节随机 → base64url 出 verifier/state；`CryptoKit.SHA256`
   出 challenge。
3. `URLComponents` 拼授权 URL（注意 scope 用 `+`、`:` 编 `%3A`）。
4. `NSWorkspace.shared.open(URL)` 调起浏览器。
5. 回调拿到 `code` → `URLSession` POST token 端点（`application/x-www-form-urlencoded`，普通 UA）。
6. 解析 token → 探针 `/api/oauth/profile` → 存本地账号库（0600）。
7. 全程超时 + 取消（用户放弃/关浏览器）→ 不写库，报错提示（EC-01）。

并发：UI 主线程不阻塞；监听/网络放后台 `Task` / 队列；导入进行中禁止半成品入库（token 先存内存，
成功才落盘）。

---

## 6. 风险点与缓解

| 风险 | 说明 | 缓解 |
|:--- | :--- | :--- |
| endpoint/client_id 变更 | Anthropic 改端点或轮换 client_id | 常量化、可配置；版本可对齐 CC 版本；clauth 同样硬编码并随版维护，社区会跟进 |
| 被误判为 device flow | 任务前提与实际不符 | 实现按 PKCE 授权码；文档/命名避免 device 措辞误导 |
| loopback 端口被占 | 随机端口冲突 | 绑 `:0` 让系统分配；失败重试几次 |
| 浏览器未打开 | `open` 失败 | 把 URL 显示给用户手动复制；listener 仍等待 |
| state/CSRF | 伪造回调 | 严格校验 `state`；非 `/callback` 路径忽略 |
| 上游拒绝 scope 集 | 6 scope 偶发被拒 | 文档：可先去掉 `org:create_api_key` 再试（clauth 注释同此建议） |
| token 响应字段缺失 | `expires_in`/`refresh_token` 可选 | 解析用 `Option`，缺失按「未知过期/无刷新」标记并仍导入 |
| 探针 `/profile` 失败 | 网络或 401 | 非致命，跳过套装识别，留待 usage 侧补 |
| 用户中途放弃 | 关页/超时 | 超时取消；不落库（EC-01）|
| 网络不可用 | 离线 | 导入不可用属边界内设计（spec §10）；UI 提示 |

---

## 7. 与安全边界的合规性

- ✅ 不伪造客户端指纹、不模拟官方请求头（登录全程无伪装头）。
- ✅ 不批量刷新 token、不做 kick（刷新按需、单账号；导入不发推理）。
- ✅ 凭据仅本地存储（0600），不云同步。
- ✅ 不登出当前账号、不改现有 Keychain item（导入只入本地库）。

**最终推荐**：实现 PKCE 授权码 + loopback 的内置登录流程，使用公开 client_id 与标准参数，不伪造任何
请求头；首账号可叠加「导入当前会话」快捷路径。可行性已由 clauth 生产实践与 Claude Code 逆向配置交叉确认。
