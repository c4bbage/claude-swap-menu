---
title: "account-credentials — 原生 App 模块设计"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# account-credentials 模块设计（Design）

> **实现变更（2026-08-21）**：OAuth 导入流程（PKCE/loopback）已删除，见 `hld.md` 顶部说明。下文相关设计描述保留作历史记录，不代表当前实现。

> 本模块与其余 3 模块同处单一 SwiftPM executable target。本 design 聚焦 account-credentials 内部：组件/协议、账号库与 Keychain 读写、OAuth 导入流程、状态流转。App 整体架构见 hld。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| 模块名称 | AccountCredentials |
| 所属 App | Claude Swap Menu |
| 职责一句话 | 管理本地账号库、以 PKCE 授权码导入新账号、一键替换 Keychain 生效凭据切换账号 |
| 涉及页面/视图 | 无自有视图；由 menu-ui 下拉面板触发（导入入口/账号行切换/删除） |
| 上游依赖 | macOS Keychain（`Claude Code-credentials`）、Claude OAuth（authorize/token/profile） |

### 1.2 模块职责边界

**负责：**
- 账号库（accounts.json）读写、账号增删、当前账号标记
- OAuth PKCE 授权码 + loopback 登录导入新账号
- 「导入当前 CC 会话」快捷路径（读现有 Keychain 入库）
- 切换：read-modify-write Keychain item（保留 mcpOAuth sibling）
- 失效账号识别（profile 探针失败/授权过期标记）

**不负责：**
- usage 查询（usage-service）、UI 渲染（menu-ui）、定时调度（app-scheduler）
- 不伪造客户端请求头、不批量刷新 token、不编辑 mcpOAuth 字段

---

## 2. 设计决策（含理由与备选）

| 决策点 | 选择 | 备选 | 理由（基于研究 `research.md`） |
|:--- | :--- | :--- | :--- |
| Keychain 读写方式 | `/usr/bin/security` 子进程（写经 `security -i` stdin） | Security.framework 直连 | 无签名二进制下 Security.framework 因 rebuild 改 ad-hoc 签名反复弹授权；`security` Apple 签名稳定，首弹永久生效。研究课题1 |
| OAuth 导入流程 | PKCE 授权码 + RFC8252 loopback | device flow / 手动粘 token | Claude 登录实为 PKCE 授权码（非 device flow），公开 client_id，无需伪造头。研究课题2 |
| 账号库主键 | account_id(UUID) 作内部主键 | email / 自增整数 | OAuth 不返回 id_token，email 来自 profile 探针且全 Optional 不稳定；account_id 是稳定 UUID。研究课题3 |
| 账号显示键 | email（fallback display_name → account_id 前 8 位） | account_id 直接显 | 满足用户"邮箱更具标识性"诉求；探针失败时优雅降级。研究课题3 |
| 首账号快捷路径 | 「导入当前 CC 会话」：读现有 Keychain claudeAiOauth 入库 | 首账号也走 PKCE | 省去首账号 PKCE、不登出当前会话；研究课题2 已确认读取可行 |
| 全新机无 CC | 首导入走正常 PKCE，不依赖现有 Keychain | 强制先装/登 CC | 避免对未装 CC 用户强制 |
| Keychain 写策略 | read-modify-write 保留 mcpOAuth sibling | 整体替换 | item 把 claudeAiOauth 与 mcpOAuth 共 blob，整体替换会踢出 MCP 登录。研究课题1/§4 |
| 切换串行化 | actor 串行化本模块对 Keychain 的访问 | 并发 | 避免 read-modify-write 竞态 |

---

## 3. 组件结构

```mermaid
graph TD
  ACC[AccountCredentials 模块]
  ACC --> VLT[AccountVault 账号库 JSON 读写/内存镜像]
  ACC --> KCH[KeychainStore /usr/bin/security 封装<br/>read-modify-write]
  ACC --> OAI[OAuthImporter PKCE+loopback 登录]
  ACC --> PRF[ProfileProbe GET /api/oauth/profile]
  ACC --> SW[Switcher applySwitch 编排]
  VLT -->|account_id 主键| ACCTBL[(accounts.json 0600)]
  KCH -->|子进程 stdin| SEC[/usr/bin/security]
  OAI -->|URLSession| AUTH[claude.com/cai/oauth/authorize]
  OAI -->|URLSession| TOK[platform.claude.com/v1/oauth/token]
  OAI -->|loopback 127.0.0.1:port| CB[code 回调]
  PRF -->|URLSession Bearer| PAPI[api.anthropic.com/api/oauth/profile]
  SW --> KCH
```

### 组件职责

| 组件 | 职责 | 关键 API |
|:--- | :--- | :--- |
| `AccountVault` | 账号库 JSON 持久化(0600) + 内存镜像 + 当前账号标记 + 增删改查 | `load/save/list/upsert/remove/current/setCurrent` |
| `KeychainStore` | 封装 `/usr/bin/security` 子进程读写 item（service `Claude Code-credentials`，account=$USER）；读=`find -w`，写=`add -U` 经 stdin，删=`delete` | `read%/write(_:_:)/delete`，内部 read-modify-write 保留 mcpOAuth |
| `OAuthImporter` | 生成 PKCE code_verifier/challenge + state + 起临时 loopback 监听 + 开浏览器授权页 + 换 token | `importAccount() async -> Account?` |
| `ProfileProbe` | 用 access_token GET `/api/oauth/profile` 取 email/display_name/account_id/subscription_tier（全 Optional，失败降级） | `probe(accessToken:) async -> Profile?` |
| `Switcher` | 切换编排：从 vault 取账号 → KeychainStore read-modify-write → 更新当前标记 → 通知 | `applySwitch(accountId:) async -> Result` |
| `AppCoordinator` 集成点 | menu-ui 操作转发到此模块，结果回写协调器 | 见 hld §3 |

---

## 4. 关键流程

### 4.1 导入新账号（PKCE，不登出当前账号）

```mermaid
sequenceDiagram
  participant U as 用户
  participant UI as menu-ui
  participant SW as AccountCredentials
  participant OAI as OAuthImporter
  participant LB as loopback 127.0.0.1
  participant AUTH as claude.com OAuth
  participant TOK as token 端点
  participant PRF as profile 探针
  participant V as AccountVault
  U->>UI: 点「导入账号」
  UI->>SW: importAccount()
  SW->>OAI: 启动 PKCE（verifier/challenge/state）
  OAI->>LB: 起临时监听 port
  OAI->>U: 打开浏览器 authorize?code_challenge=...&state=...
  U->>AUTH: 登录/授权另一账号
  AUTH-->>LB: redirect ?code=...&state=...
  LB-->>OAI: code（校验 state）
  OAI->>TOK: POST code+verifier 换 access/refresh_token
  TOK-->>OAI: {access_token, refresh_token, expires_in, scope}
  OAI->>PRF: GET /api/oauth/profile(Bearer)
  PRF-->>OAI: {email?, display_name?, account_id?, subscription_tier?}
  OAI-->>SW: Account(token + profile，profile 字段可空)
  SW->>V: upsert(account_id 主键，含标记)
  Note over SW,V: 不触 Keychain，不打断当前账号
  SW-->>UI: 成功并更新菜单
```

> 探针失败时：account_id 缺失 → 临时 UUID 占位入库 + 标记「需重试探针」；email 缺失 → 显示键降级 display_name → 「<account_id 前8位>」。

### 4.2 快捷导入当前 CC 会话（首账号）

```mermaid
sequenceDiagram
  participant U as 用户
  participant UI as menu-ui
  participant SW as AccountCredentials
  participant KCH as KeychainStore
  participant PRF as ProfileProbe
  participant V as AccountVault
  U->>UI: 点「导入当前 CC 会话」
  UI->>SW: importCurrentSession()
  SW->>KCH: read blob(service)
  KCH-->>SW: JSON{claudeAiOauth:{...}, mcpOAuth:{...}}
  Note over SW: 不修改、不写回 Keychain
  SW->>PRF: probe(accessToken)
  PRF-->>SW: Profile
  SW->>V: upsert(account_id 主键) + setCurrent
  SW-->>UI: 成功（账号库 +1，当前账号=该账号）
```

### 4.3 一键切换账号

```mermaid
sequenceDiagram
  participant U as 用户
  participant UI as menu-ui
  participant SW as AccountCredentials
  participant KCH as KeychainStore
  participant V as AccountVault
  U->>UI: 选账号B「切换」
  UI->>SW: applySwitch(B.accountId)
  SW->>V当前账号=A
  SW->>KCH: read blob
  KCH-->>SW: blob{claudeAiOauth:A, mcpOAuth, ...}
  SW->>SW: merge：留 mcpOAuth sibling，换 claudeAiOauth=B
  SW->>KCH: write blob(add -U 经 stdin)
  KCH-->>SW: ok
  SW->>V: setCurrent(B.accountId)
  SW-->>UI: 切换成功（当前=B）
```

> 读失败（Keychain 锁定/headless）：降级为「仅写 login（牺牲 sibling）」并向用户告警「可能需重登 MCP」。写失败：保持原凭据不变（EC-02），不半替换。

### 4.4 切换状态机（applySwitch）

```mermaid
stateDiagram-v2
  [*] --> Reading: applySwitch(accountId)
  Reading --> Merging: 读到 blob
  Reading --> DegradedWrite: 读失败(锁定/headless)
  Merging --> Writing: 合并(换claudeAiOauth,保mcpOAuth)
  Writing --> Done: 写成功
  Writing --> Failed: 写失败
  DegradedWrite --> Done: 仅写login成功(告警)
  DegradedWrite --> Failed: 写失败
  Failed --> [*]: 保持原凭据(EC-02)
  Done --> [*]: 更新当前标记+通知
```

---

## 5. 副作用与错误处理

| 操作 | 副作用 | 错误处理 |
|:--- | :--- | :--- |
| PKCE 导入 | 开浏览器 + 临时 loopback 监听（结束即关） | 用户取消/state 不符/换码失败 → 状态 failed，账号库不变（EC-01） |
| 切换 | 改 Keychain item data | 写失败保持原凭据（EC-02），读失败降级告警 |
| 删除当前账号 | （受 EC-03 保护）阻止/要求先切换 | 直接拒绝并提示 |
| profile 探针 | 一次 GET | 失败字段降级 None，不阻断入库 |
| 账号库写 | 写 accounts.json(0600) | 写失败提示，内存镜像仍生效 |

---

## 6. 并发与线程

- `@MainActor`: 账号库镜像、当前标记、对 menu-ui 结果回写
- 后台 `Task`: `Process`（security 子进程）、URLSession（OAuth/profile）、loopback 监听、JSON 文件 IO
- `KeychainAccessActor`：串行化 read-modify-write（防竞态）；切换/快捷导入互斥
- 同账号导入与切换互斥（vault 操作经 actor 串行化）

---

## 7. 持久化要点（详见 data-model.md）

- `accounts.json`（0600，路径 `~/Library/Application Support/ClaudeSwapMenu/`）：账号数组 + currentId
- Keychain item：service `Claude Code-credentials`，account=$USER，data=JSON blob（claudeAiOauth + mcpOAuth + …）
- UserDefaults（suiteName `com.cgy.claudeswapmenu`）：不存凭据；存非敏感首选项（如有）

---

## 8. 安全合规

- token 不入 `security` argv（经 `-i` stdin）；不写日志
- OAuth 仅 PKCE+state+code 公开参数，**不伪造请求头**（与研究结论一致）
- read-modify-write 保留 mcpOAuth（不踢出 MCP 登录）
- 账号库 0600；access_token/refresh_token 不在 menu-ui 显示

---

## 9. 验收映射（spec AC → design 落点）

- AC-01 导入+标记 → §4.1
- AC-02 导入失败不变 → §5（EC-01）
- AC-03 重启保持 → AccountVault 持久化 §7
- AC-04 切换生效 → §4.3
- AC-05 离线切换 → §4.3（Keychain 本地，不联网）
- AC-06 写失败不变 → §4.4 Failed 分支
- AC-07 删当前阻止 → §5（EC-03）
