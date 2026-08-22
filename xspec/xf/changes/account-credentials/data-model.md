---
title: "account-credentials — 原生 App 本地数据模型"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# account-credentials 本地数据模型（Data Model）

> 定义账号库 JSON Schema、Keychain item blob 结构、OAuth/profile 响应结构与字段。只覆盖本模块本地持久化；不涉及 usage 缓存（usage-service）。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| 所属 App | Claude Swap Menu |
| 模块 | account-credentials |
| 持久化载体 | JSON 文件 `accounts.json`（0600） + macOS Keychain item（生效凭据，共享 CC item） |
| 同步 | 无（仅本地） |
| 敏感等级 | 高（access_token/refresh_token） |

---

## 2. accounts.json Schema

**路径**：`~/Library/Application Support/ClaudeSwapMenu/accounts.json`，权限 `0600`。

**顶层结构**：

```json
{
  "version": 1,
  "currentId": "acc-uuid-xxxx",
  "accounts": [ Account, ... ]
}
```

| 字段 | 类型 | 必填 | 说明 |
|:--- | :--- | :---: | :--- |
| version | Int | 是 | schema 版本，当前 `1`（迁移用） |
| currentId | String? | 否 | 当前生效账号的 account_id；无账号时 null |
| accounts | [Account] | 是 | 账号数组 |

**Account 结构**：

```json
{
  "accountId": "uuid-稳定主键",
  "label": "work",
  "oauth": {
    "accessToken": "sk-ant-...",
    "refreshToken": "sk-ant-...",
    "expiresAt": 1787240765262,
    "refreshTokenExpiresAt": 1796000000000,
    "scopes": ["user:inference", "..."]
  },
  "profile": {
    "email": "user@example.com",
    "displayName": "Example User",
    "subscriptionTier": "pro"
  },
  "status": {
    "needsReauth": false,
    "probePending": false,
    "lastProbeAt": 1787240765262
  },
  "importedAt": 1787240765262
}
```

| 字段 | 类型 | 必填 | 说明 |
|:--- | :--- | :---: | :--- |
| accountId | String | 是 | **内部主键**（UUID，来自 profile 探针；探针失败时临时 UUID 占位+probePending，回填） |
| label | String? | 否 | 用户自定义别名；菜单显示优先级 <
| oauth.accessToken | String | 是 | 查询 usage / 探针用 |
| oauth.refreshToken | String | 是 | （MVP 不主动刷新；仅按需手动脉冲） |
| oauth.expiresAt | Int64(ms) | 是 | access_token 过期时间（OAuth token expires_in 换算） |
| oauth.refreshTokenExpiresAt | Int64(ms)? | 否 | refresh_token 过期；缺失则未知 |
| oauth.scopes | [String] | 是 | token response scope |
| profile.email | String? | 否 | **显示键首选**（探针可空） |
| profile.displayName | String? | 否 | 显示 fallback |
| profile.subscriptionTier | String? | 否 | 套餐标识（pro/free/...） |
| status.needsReauth | Bool | 是 | 授权失效标记（FR-06/EC-04） |
| status.probePending | Bool | 是 | account_id 未回填，需重探针 |
| status.lastProbeAt | Int64(ms)? | 否 | 上次探针时间 |
| importedAt | Int64(ms) | 是 | 入库时间 |

### 显示键解析规则（实现规约）

```
displayLabel(account):
  1. account.label              （用户自定义优先）
  2. account.profile.email
  3. account.profile.displayName
  4. "acct-" + accountId[0..7]  （前8位）
```

> 约束：`accountId` 唯一（upsert 去重）；email 不作唯一约束（同一账号多邮箱/可空），仅显示用。

---

## 3. Keychain item blob 结构（生效凭据，与 CC 共享）

**item 属性**：class=generic-password，service=`Claude Code-credentials`，account=`$USER`，data=JSON blob。

**blob 顶层结构**（CC 创建，本模块 read-modify-write）：

```json
{
  "claudeAiOauth": {
    "accessToken": "...",
    "refreshToken": "...",
    "expiresAt": 1787240765262,
    "refreshTokenExpiresAt": 1796000000000,
    "scopes": ["..."],
    "subscriptionType": "pro",
    "rateLimitTier": "..."
  },
  "mcpOAuth": { "...": "MCP server tokens，本模块不编辑，整体保留" },
  "<其他账号级 sibling key>": "..."
}
```

### read-modify-write 合并规则

| 场景 | 处理 |
|:--- | :--- |
| **切换账号**写生效凭据 | 读 blob → 替换 `claudeAiOauth` 为目标账号 oauth → 丢弃旧账号级 sibling key（避免错账号残留）→ **保留 `mcpOAuth` 等账号无关 sibling** → 整体写回 |
| 读失败（locked/headless） | 降级：仅写 `claudeAiOauth`（牺牲 sibling），向用户告警「可能需重登 MCP」 |
| 写（add -U） | 经 `/usr/bin/security -i` stdin 投递命令，token 不入 argv；不改 ACL |

### 与 accounts.json 的关系

- accounts.json = 账号库（多账号），**本工具拥有**
- Keychain item blob.claudeAiOauth = 当前生效凭据，**与 CC 共享**
- 切换 = 把 accounts.json 中某账号的 oauth 写入 Keychain blob.claudeAiOauth（经 read-modify-write）
- 快捷导入 = 反向（读 Keychain blob.claudeAiOauth → 入 accounts.json）

---

## 4. OAuth / profile 响应结构（解析规约）

### token 端点响应（POST `/v1/oauth/token`）

```json
{ "access_token": "...", "token_type": "bearer", "expires_in": 28800, "refresh_token": "...", "scope": "user:inference ..." }
```

- 无 `id_token`（非 OIDC，研究课题3结论）
- `expiresAt` = now + expires_in*1000；`refreshTokenExpiresAt` 不在响应中（按 refresh token 自身有效期，缺失则 null）

### profile 探针响应（GET `/api/oauth/profile`，Bearer）

```json
{ "email": "...?", "display_name": "...?", "account_id": "...?", "subscription_tier": "...?" }
```

- 四字段**全 Optional**，探针失败/字段缺失时全 None（研究课题3结论）
- `account_id` 拿到即为稳定 UUID；`email` 不保证唯一/非空

---

## 5. 迁移策略

| 版本 | 迁移点 | 说明 |
|:--- | :--- | :--- |
| v1 → v2（未来） | schema 变更 | 读取旧 version → 转换 → 写新 version；启动时自检迁移 |
| 全新机 | 无 accounts.json | 空库初始化 `{version:1,currentId:null,accounts:[]}` |
| 损坏文件 | JSON 解析失败 | 提示用户，备份后重建空库（不覆盖未读出的原文件） |

---

## 6. 权限与安全

- accounts.json `0600`；目录 `0700`
- access_token/refresh_token 仅写 accounts.json 与（切换时）Keychain；不入日志、不入 UserDefaults
- Keychain 写经 stdin 不入 argv；不记录 blob 内容
