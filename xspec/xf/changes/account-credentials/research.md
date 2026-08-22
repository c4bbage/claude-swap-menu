---
title: "account-credentials — 技术研究索引"
module_type: native-app
status: final
date: "2026-08-20"
---

# Research 索引 — account-credentials

> xf-research 产物。仅研究、不改 spec/hld/change.yaml/PRODUCT。两个课题均为**深研究**，
> 各有独立子文件；下表「结论摘要」原文供主 agent 据此调整 hld。

## 索引表

| # | 课题 | 深浅 | 子文件 | 结论摘要 | 推荐 |
|:--- | :--- | :---: | :--- | :--- | :--- |
| 1 | Keychain 读写方式选型（Security.framework 直连 vs `/usr/bin/security` 子进程；无代码签名下的授权弹窗行为；`add-generic-password -U` 对 ACL/sibling 影响） | 深 | [`research/keychain-access-method.md`](research/keychain-access-method.md) | 无 Xcode/无签名下，`Security.framework` 直连会因每次 `swift build` 改变 ad-hoc 签名致读授权**反复弹框**；而 Apple 签名稳定的 `/usr/bin/security` 对同一 item 的「Always Allow」**首弹后永久生效**，写入不弹框、不改 ACL。CC 的 item 把 `claudeAiOauth` 与 `mcpOAuth` 等 sibling 共存于一个 blob，`-U` 整体替换会踢出 MCP 登录，故必须 **read-modify-write** 保留 sibling。 | 走 `/usr/bin/security` 子进程，**写经 `security -i` stdin**（token 不入 argv），全程 read-modify-write；读侧首弹纳入首启引导。 |
| 2 | OAuth 登录导入新账号（能否不登出当前账号、不伪造请求头捕获新账号 token；首/后续账号是否一致） | 深 | [`research/oauth-device-flow-import.md`](research/oauth-device-flow-import.md) | Claude Code 登录实为 **PKCE 授权码流程 + RFC 8252 loopback 回调**（非 device flow），用公开 `client_id=9d1c250a-...`、authorize `claude.com/cai/oauth/authorize`、token `platform.claude.com/v1/oauth/token`；授权/换码仅带 PKCE+state+code，**无需伪造任何请求头**，clauth 生产已跑通。首/后续账号流程一致；导入只入本地账号库、不触 Keychain，故不打断当前账号。模拟头仅对**推理** `/v1/messages` 有要求，不波及导入。 | 实现内置 PKCE 授权码 + loopback 登录，标准参数、不伪造头；首账号可叠加「导入当前会话」快捷路径。 |
| 3 | 账号库主键：Claude OAuth 的 id_token 是否稳定含 email / 主键选 email 还是 account_id | 浅 | [`research/account-identity-key.md`](research/account-identity-key.md) | Claude OAuth 登录**不返回 `id_token`（JWT）**——token 端点仅回 `{access_token, token_type, expires_in, refresh_token, scope}`，请求的 6 scope 不含 `openid`（plain OAuth2 非 OIDC，按规范不签发 id_token），无从自 id_token 取 email。`email` 与 `account_id` 实际来自另一次 `GET /api/oauth/profile` 探针，响应 `{email, display_name, account_id, subscription_tier}` **四字段全 Optional、探针失败时全 None**——email 既不"稳定包含"也不唯一；account_id 一旦拿到即为稳定 UUID（不随会话/刷新变化），clauth 即以 `account_uuid` 为 profile 锚。 | 内部主键/唯一约束用 `account_id`（UUID，首启探针失败时先入库再靠后续 `/profile` 回填）；显示用 `email`，fallback 序 `email → display_name → account_id 前 8 位`。与用户"邮箱作显示键、内部两者并存"倾向一致，亦与 clauth 及 CC 逆向 codex registry（account_id 首要、email 次要去重）实践一致。 |

## 关键交叉结论（供 hld 取用）

1. **Keychain 读写**：选 `/usr/bin/security` 子进程（与 clauth 同处境同选；CCSwitcher 的 `security-framework` 直连仅适用于有签名 .app，不适合本工具无签名二进制）。写入用 `security -i` 行协议经 stdin；读用 `find-generic-password -w`；写用 `add-generic-password -U`；删用 `delete-generic-password`。service=`Claude Code-credentials`，account=`$USER`。全程 read-modify-write 保 `mcpOAuth`。读首次弹框（CC item 默认拒所有 app），对 `security` 授权一次长期有效；写入静默不弹。
2. **OAuth 导入**：PKCE 授权码 + loopback，公开 client_id，不伪造头，合规安全边界。导入只写本地账号库；切到生效凭据才触 Keychain（走课题 1）。流程对首/后续账号一致。
3. **两课题协同**：导入（课题 2）产出 token 入本地库；切换（课题 1 写 Keychain）使某账号生效。导入阶段刻意不碰 Keychain，是「不打断当前账号」的实现关键。

## 证据来源

- clauth 仓库 `uwuclxdy/clauth`（分支 `mommy`，v0.14.0）`SECURITY.md` / `src/keychain.rs` / `src/oauth_login.rs`（含 2026-08-12 实测注释）。
- Claude Code 逆向 `Kuberwastaken/claude-code` `src-rust/crates/core/src/oauth_config.rs`（端点/client_id/scopes/PKCE 真值）。
- Apple `SecItemAdd(_:_:)` 文档（macOS 10.6+，阻塞调用线程）。
