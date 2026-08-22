---
title: "课题 3（浅研究）：账号库主键 — id_token 是否稳定含 email / 主键选 email 还是 account_id"
module_type: native-app
status: final
date: "2026-08-20"
---

# 课题 3（浅研究）：账号库主键 — id_token 是否稳定含 email / 主键选 email 还是 account_id

> **结论先行（推荐）：** Claude Code 的 Claude OAuth 登录**不返回 `id_token`（JWT）**——
> token 端点只回 `{access_token, token_type, expires_in, refresh_token, scope}`，且请求的 6 个 scope 里
> **没有 `openid`**（这是 plain OAuth2，非 OIDC；按 OpenID Connect Core §3.1.2.1，AS 仅在 `openid` scope
> 授予时才签发 id_token）。故**无法从 id_token 取 email，这条路根本不存在**。`email` 与 `account_id`
> 实际来自**另一次** `GET /api/oauth/profile`（Bearer access_token）探针，响应为
> `{email, display_name, account_id, subscription_tier}`，**四个字段全部 Optional、探针失败时全 None**。
> 因此 email 既不"稳定包含"也不唯一。**推荐：内部主键/唯一约束用 `account_id`（UUID，最稳），
> 显示用 `email`（带 display_name 兜底）**——与用户已表达倾向一致；schema 上两者都设 `Option`（首启探针
> 可能失败），account_id 缺失时先入库再靠后续探针回填。

---

## 1. id_token 这条路：不存在

### 1.1 token 端点的 wire 真值（无 id_token）

两个独立来源都把 `platform.claude.com/v1/oauth/token` 的响应建模为同构的 5 字段，**均无 `id_token`**：

- clauth `src/oauth.rs::TokenResponse`（已在 CC v2.1.199 上做 wire-parity 校验）：
  ```rust
  struct TokenResponse {
      access_token: String,
      refresh_token: String,      // clauth 登录路径必回，故非 Option
      expires_in: u64,
      scope: Option<String>,
  }
  ```
- CC 逆向 `Kuberwastaken/claude-code` `oauth_config.rs::TokenResponse`：
  ```rust
  struct TokenResponse {
      access_token: String,
      token_type: String,
      expires_in: Option<u64>,
      refresh_token: Option<String>,
      scope: Option<String>,
  }
  ```

serde 默认不 `deny_unknown_fields`，故"结构体没字段"严格说不等于"线路上一定没该字段"。但两份独立逆向
都不收 `id_token`、clauth 用同一 response 已跑通生产登录，可判定**线路上 Claude OAuth 不下发 id_token**。

### 1.2 为什么没有：scope 里没有 `openid`

CC 登录请求的 6 scope（两份逆向一致）：

```
org:create_api_key user:profile user:inference
user:sessions:claude_code user:mcp_servers user:file_upload
```

**无 `openid` scope。** 按 OpenID Connect Core §3.1.2.1，授权服务器**仅在 `openid` scope 被请求且被授予时**
才签发 `id_token`；否则这是普通 OAuth2 授权码流程，不下发 id_token。Anthropic 端点表现得正是普通
OAuth2（opaque Bearer access_token + refresh_token，非 OIDC JWT）。所以"用 id_token 的 email claim 当账号
标识"这条设计**无从成立**——没有 id_token 可解析。

> 旁证：CC 逆向里对 **Codex/OpenAI** token 才用 `jwt_identity()` 解 access_token（OpenAI access_token 自身
> 是 JWT、含 email/account_id），而 **Claude 路径不解 access_token**——它不是 JWT，是 opaque。两类 OAuth
> 身份获取方式不同，研究本课题（Claude 账号）时不要把 Codex 的 JWT 路径误用到 Claude。

## 2. email / account_id 的真实来源：`/api/oauth/profile` 探针，全部 Optional

换码成功后 clauth `login_with` 立即发一次（CC 逆向 `fetch_oauth_profile` 同形）：

```
GET <api>/api/oauth/profile      # clauth/本工具既有课题2 子文件用 api.anthropic.com 前缀；
                                 # CC 逆向 oauth_config.rs 写 /api/auth/oauth/profile（疑似 console 变体）
Authorization: Bearer <access_token>
```

> 路径细微差异不影响本文结论：两份实现对**响应形状**完全一致。

响应（CC 逆向 `OAuthProfile`，clauth `probe_login_profile` 同构）：

```rust
struct OAuthProfile {
    email: Option<String>,
    display_name: Option<String>,
    account_id: Option<String>,        // 账号 UUID
    subscription_tier: Option<String>, // pro / max5 / max20 / claude_code_max …
}
```

关键性质：

1. **四个字段全部 `Option`**——探针非 2xx 时两份实现都回**全 None**（CC 逆向 `Ok(OAuthProfile::default())`；
   clauth 探针失败时 `account_uuid` 留 `None`、`subscription_type` 留 `None`）。
2. 探针是 **best-effort**：失败不阻断登录（两份实现都如此，满足 spec EC-01 的"不阻断"语义）。
3. `email` 不保证存在、不保证是主邮箱、不保证唯一；`account_id` 同样不保证首启就有。

故：**email 既不"稳定包含"，也不唯一**；`account_id` 也不"稳定包含"，但**一旦拿到就是稳定 UUID**，
不会随会话或 refresh 改变。

## 3. email vs account_id 作为主键的对比

| 维度 | email | account_id (UUID) |
|:--- | :--- | :--- |
| 是否被 id_token 携带 | ❌ 根本无 id_token | ❌ |
| 是否被 profile 探针携带 | Option，可能 None | Option，可能 None（首启） |
| 跨会话稳定性 | 弱：用户改主邮箱、同账号多邮箱 | 强：UUID 不变 |
| 唯一性 | 同一账号可能多邮箱；不同账号不撞 | 全局唯一 |
| 用户可读性 | 强（用户友好） | 弱（UUID 截断才可读） |
| clauth 的实际选择 | 不作主键，仅显示 | **作 account 锚**（`LoginOutcome.account_uuid`） |
| CC 逆向 codex registry 的匹配序 | 次要匹配项 | 首要匹配项（见下） |

CC 逆向 `save_codex_tokens_and_register` 的去重匹配（codex 路径，身份语义同构）：

```rust
.find(|p| {
    (identity.email.is_some() && p.email == identity.email)                  // 次要
        || (tokens.account_id.is_some() && p.account_id == tokens.account_id) // 首要
        || (identity.account_id.is_some() && p.account_id == identity.account_id)
})
```

生成 profile id 的兜底序：`email 的 local-part → token 的 account_id → jwt 的 account_id → "account"`。
即**官方社区实现也以 account_id 为锚、email 为显示与次要匹配**——与本工具的推荐一致。

## 4. 推荐（落到本工具 schema）

**主键 = `account_id`（UUID）；显示 = `email`（带 fallback）。** 与用户已表达倾向（"邮箱作显示键、内部
两者并存"）一致，且与 clauth / CC 逆向实践一致。

schema 落地要点（供 data-model 取用，本文档不定义 schema）：

- `account_id: Option<UUID>` —— 主键候选；首启探针失败时为 None，**先入库再回填**。
- `email: Option<String>` —— 显示键；fallback 序 `email → display_name → account_id 前 8 位 → refresh_token sha256 前 8 位`。
- `display_name: Option<String>` —— 显示次选。
- `subscription_type: Option<...>` —— 套餐；首启可能 None，由 usage 模块或后续探针回填（与课题 2 §5 一致）。
- `access_token: String` / `refresh_token: Option<String>`（单次性，每次 refresh 轮换）/ `expires_at: Option<i64 ms>` / `scopes: Option<Vec<String>>`。
- `is_current: bool` —— 当前标记（与主键分离，避免删除当前账号时的主键耦合问题）。
- **唯一约束**：`account_id` 非空时按 `account_id` 去重；为空时允许临时条目，待 `/profile` 回填后合并
  （clauth 称 "hourly ride-along backfill"）。**不要**用 refresh_token hash 去重——同账号每次登录都换 refresh_token。

边界提醒：

- email 可能跨账号"搬家"（用户解绑再绑到另一账号），不能作唯一约束。
- 不要因 email 为 None 就拒绝导入（满足 spec EC-01 的"不阻断"；clauth 同此）。
- 切换/导入时若 account_id 仍 None，可用 access_token sha256 前缀做临时显示，避免 UI 显示"未知"。
- account_id 与 access_token 的关系：account_id 来自 profile 探针；access_token 是 opaque 凭据，二者非同物。

## 5. 安全边界

- 仅研究标准 OAuth/OIDC 字段，未伪造任何请求头；profile 探针仅带 `Bearer access_token`（与 clauth 一致）。
- 结论不依赖任何客户端伪装——id_token 缺失是 IdP 行为，与请求头无关。

## 6. 证据来源

- clauth `uwuclxdy/clauth` 分支 `mommy`：`src/oauth.rs`（`TokenResponse` 无 id_token）、
  `src/oauth_login.rs`（`login_with` → `probe_login_profile`；`LoginOutcome.account_uuid: Option<AccountId>`；
  注释明示 "subscriptionType is not in the token response"）。
- CC 逆向 `Kuberwastaken/claude-code` `src-rust/crates/core/src/oauth_config.rs`：
  `TokenResponse`（无 id_token）、`OAuthProfile`（四字段全 Optional）、`fetch_oauth_profile` 失败回 `default()`、
  `save_codex_tokens_and_register` 的 codex registry 去重与 id 兜底序。
- OpenID Connect Core §3.1.2.1：`id_token` 仅在 `openid` scope 授予时签发——CC 请求的 6 scope 不含 `openid`，
  故无 id_token，与 wire 观测一致。
- 既有课题 2 子文件 `oauth-device-flow-import.md` §5/§6 已记 token response 字段与 `/api/oauth/profile`
  探针取 `email/display_name/account_id/subscription_tier`；本文档确认其字段 **Optional** 性与 account_id
  相对 email 的稳定性优势，给出主键结论。
