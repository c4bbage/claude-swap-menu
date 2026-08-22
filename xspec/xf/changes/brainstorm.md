# 头脑风暴 — CHG-20260820-001

**发起时间**：2026-08-20

---

## 1. 原始需求

> 构建 Claude Swap Menu 的核心功能全集（本项目首条需求）。用户为多账号 Claude Code（ChatGPT OAuth 登录）重度用户，希望用 macOS 菜单栏小工具统一查看各账号 5h/7d 额度、一键切换账号，并尽量规避 Anthropic 封号风控。
>
> 范围以 PRODUCT.md 已定义的产品边界为准，本 MVP 覆盖全部 4 个模块（account-credentials / usage-service / menu-ui / app-scheduler），不扩大范围（自动切换、历史趋势、系统通知等留待 V2）。

---

## 2. 发散想法

### 功能方向

| 编号 | 想法 | 一句话描述 | 值得深入？ |
| :--- | :--- | :--- | :--- |
| F1 | Keychain 凭据管理 | 读写 macOS Keychain 的 Claude Code-credentials，备份/导入导出各账号 | ⭐ |
| F2 | 一键切换账号 | 整体 read-modify-write 替换 claudeAiOauth + 重启 Claude Code（纯本地零网络） | ⭐ |
| F3 | Usage 查询与缓存 | 查 usage 接口、写本地缓存、失败降级显示旧数据 | ⭐ |
| F4 | 低频刷新调度 | 默认 10 分钟刷新（可关）+ 指数退避，规避风控 | ⭐ |
| F5 | 菜单栏状态展示 | 状态图标绿/黄/红/灰 + 下拉面板展示各账号用量条与操作 | ⭐ |
| F6 | 自动切换（fallback） | 额度用尽自动切到下一个有额度的账号 | —（V2） |
| F7 | 用量历史趋势 | 记录用量变化趋势与预计剩余时间 | —（V2） |
| F8 | 额度用尽系统通知 | 额度快满时弹 macOS 通知 | —（V2） |

### 用户场景

- **场景 1**：多账号重度用户正在 Claude Code 里写代码，菜单栏图标由绿变黄/红，他点一下下拉面板，看到当前账号 5h 快用完、另一个账号充足，一键切换到有额度的账号，无需重开浏览器逐账号查。
- **场景 2**：在意安全的用户不希望高频轮询 usage 或批量刷新 token 触发风控；他期望切换是纯本地的（改 Keychain），查询低频且失败时仍能用缓存查看旧数据。
- **场景 3**：轻量工具偏好者希望工具常驻菜单栏但不打扰工作流——后台静默、手动/低频刷新、图标着色一眼提示状态。

### 参考案例

| 产品/功能 | 可借鉴的点 | 与我们的差异 |
| :--- | :--- | :--- |
| clauth | 多账号按 Keychain service 切换、usage 缓存降级、指数退避 | clauth 模拟官方客户端头 + 批量刷新 token（高风险）；我们不做，只用真实 OAuth token 查询 |
| Claude Code statusline | 通过查 usage 接口展示 5h/7d 额度 | statusline 嵌入 Claude 内；我们做独立菜单栏工具，支持多账号聚合 |
| Raycast / rcmd | 菜单栏常驻、命令面板交互、后台静默 | 我们是专用单一工具，仅聚焦 Claude 多账号额度与切换 |

### 技术可能性

- Swift + AppKit（NSStatusItem）单二进制，SwiftPM 构建，符合轻量常驻定位（无 Xcode，用命令行工具链）。
- Keychain 读写用 /usr/bin/security（签名稳定，授权一次永久生效）；完整 item read-modify-write 保留 mcpOAuth 等 sibling。
- Usage 查询走 `api.anthropic.com/api/oauth/usage`，用真实 access_token + 普通 UA，不伪造客户端指纹。
- 本地缓存 `usage_cache.json`（0600）+ 低频刷新（默认 10min、可关）+ 指数退避。

### 开放问题

- 切换后具体如何重启 Claude Code（结束进程 vs 提示用户手动重开）？
- usage 接口的响应结构与 5h/7d 窗口字段（reset_at）的解析细节。
- 在没有 Xcode 的环境下，SwiftPM 二进制作菜单栏常驻的稳定运行方式。

---

## 3. 初步聚焦

### 推荐深入的方向

1. **核心能力全集（MVP）**：Keychain 凭据管理 + 一键切换 + usage 查询缓存 + 低频调度 + 菜单栏展示，覆盖 PRODUCT 全部边界（F1–F5）。
2. **安全默认**：切换纯本地、查询低频被动 + 本地缓存 + 失败降级，规避风控（对应 F3/F4 的安全设计）。

### 建议排除的方向

- **F6 自动切换 / F7 历史趋势 / F8 系统通知**：属 V2，超出 PRODUCT MVP 边界，本需求不纳入。

---

## 4. 下一步

> 头脑风暴结束后，自动进入澄清确认环节，将聚焦的方向收敛为明确的需求规范。
