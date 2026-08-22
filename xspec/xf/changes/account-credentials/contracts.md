---
title: "account-credentials — 模块接口契约"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# account-credentials 接口契约（Contracts）

> 本模块为单二进制内部的逻辑模块，**无跨进程 / 对外 HTTP 契约**。本文件记录供其他模块（usage-service / app-scheduler / menu-ui）调用的**进程内 Swift 接口**，用于 detail 阶段模块间对齐与依赖方向校验。依赖类型遵循 PRODUCT.md（usage-service / app-scheduler / menu-ui → account-credentials = 接口调用）。

---

## 1. 对外接口（Swift API）

> 以 `actor AccountCredentials` 暴露（串行化 Keychain 访问与账号库写）。

### 1.1 账号列表与当前账号

| 方法 | 签名（规约） | 调用方 | 说明 |
|:--- | :--- | :--- | :--- |
| 当前账号 | `var currentAccount: Account?` | menu-ui / app-scheduler | 返回 currentId 对应 Account（无则 nil） |
| 全部账号 | `func listAccounts() -> [Account]` | menu-ui / app-scheduler | 账号库镜像（按导入时间或 label 排序） |
| 当前标记 | `var currentId: String?` | app-scheduler（状态判断） | 当前生效 account_id |

### 1.2 凭据读取（供 usage-service 查询）

| 方法 | 签名 | 调用方 | 说明 |
|:--- | :--- | :--- | :--- |
| 取凭据 | `func accessToken(for accountId: String) -> String?` | usage-service | 返回该账号 access_token（仅内存，不落 usage 日志）；needsReauth=true 或 nil 时返回 nil |

### 1.3 导入（供 menu-ui 触发）

> `importAccount()`（PKCE 带外导入）已删除：它与官方 Claude Code 共用 client_id + loopback 回调，贴近 PRODUCT.md「不模拟官方客户端」边界，且不带来 `importCurrentSession()` 之外的新能力，反而多出「导入后 currentId 与 Keychain 实际活跃账号不一致」的结构性问题。导入唯一入口现在是快捷导入当前会话。

| 方法 | 签名 | 调用方 | 说明 |
|:--- | :--- | :--- | :--- |
| 快捷导入当前会话 | `func importCurrentSession() async -> Result<Account, ImportError>` | menu-ui | 读现有 Keychain 入库（不篡改 Keychain）；导入新账号唯一入口 |

### 1.4 切换（供 menu-ui / V2 app-scheduler 触发）

| 方法 | 签名 | 调用方 | 说明 |
|:--- | :--- | :--- | :--- |
| 切换 | `func applySwitch(accountId: String) async -> Result<Void, SwitchError>` | menu-ui | read-modify-write Keychain + 设当前；MVP 唯一切换入口 |
| （V2 gate） | `func applySwitchV2(...)` | app-scheduler（V2，MVP disabled） | 预留：自动切换触发；本期不实现 |

### 1.5 删除（供 menu-ui 触发）

| 方法 | 签名 | 调用方 | 说明 |
|:--- | :--- | :--- | :--- |
| 删除账号 | `func removeAccount(accountId: String) async throws` | menu-ui | 删库账号；若是当前账号则阻止（EC-03） |

### 1.6 状态标记（供 menu-ui 展示）

| 方法 | 签名 | 调用方 | 说明 |
|:--- | :--- | :--- | :--- |
| 失效标记 | `func accountsStatus() -> [String: AccountStatus]` | menu-ui | needsReauth / probePending 等（FR-06/EC-04） |
| 标记失效 | `func markNeedsReauth(accountId: String, needsReauth: Bool = true) async` | usage-service | 探测到 401/authFailed 时回写失效标记（EC-04） |

---

## 2. 数据类型（跨模块共享）

```swift
struct Account { let accountId: String; var label: String?; let oauth: OAuth; var profile: Profile?; var status: AccountStatus; let importedAt: Int64 }
struct OAuth { let accessToken: String; let refreshToken: String; let expiresAt: Int64; let refreshTokenExpiresAt: Int64?; let scopes: [String] }
struct Profile { let email: String?; let displayName: String?; let subscriptionTier: String?; /* account_id 即 Account.accountId */ }
struct AccountStatus { var needsReauth: Bool; var probePending: Bool; var lastProbeAt: Int64? }
enum ImportError { case userCancelled, stateMismatch, exchangeFailed(Error), probeFailed }
enum SwitchError { case keychainReadFailed, keychainWriteFailed, accountNotFound }
```

> Account/OAuth/Profile 字段定义与 `data-model.md §2` 一致；其它模块只读消费。
>
> `degradedWriteLostSibling` 已移除：read-modify-write 现在只在「确实没有 Keychain item」时按空 blob 重建，
> 读超时/读失败一律中止并返回 `keychainReadFailed`，不存在「降级写入并丢失 sibling」这条路径。

---

## 3. 依赖方向校验（对齐 PRODUCT.md）

| 依赖方 | → account-credentials | 类型 | 用途 | PRODUCT 声明一致？ |
|:--- | :--- | :--- | :--- | :---: |
| usage-service | accessToken(for:) | 接口调用 | 取 token 查 usage | ✓ |
| app-scheduler | currentId/listAccounts | 接口调用 | 状态判断 +（V2）切换 | ✓（MVP 不触发切换） |
| menu-ui | import/applySwitch/remove/list/status | 接口调用 | 用户操作转发 + 展示 | ✓ |

> 无反向依赖（account-credentials 不调用 usage-service/menu-ui/app-scheduler）。无循环。
