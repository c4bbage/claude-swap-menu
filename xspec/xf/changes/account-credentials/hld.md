---
title: "account-credentials — 原生 App 高层设计"
module_type: native-app
version: "0.1"
status: Draft
date: "2026-08-20"
---

# account-credentials 高层设计（HLD）

> **实现变更（2026-08-21）**：文档中「OAuth 导入 / PKCE / loopback 回调」相关内容描述的是**已删除**的路径（`PKCE.swift`、`OAuthImporter.swift`）。删除原因：该路径与「导入当前 CC 会话」需要同一次浏览器登录才能拿到凭据，不带来新能力；且它复用官方 client_id + loopback 回调，贴近 PRODUCT.md「不模拟官方客户端」边界；导入完成后 `currentId` 与 Keychain 实际活跃账号还可能不一致。导入新账号现在唯一路径是「先在 Claude Code 里登录 → 导入当前会话」。下文涉及 PKCE/loopback 的架构描述保留作历史记录，不代表当前实现；权威接口见 `contracts.md §1.3`，任务状态见 `task.md` US-1。

> 本模块与本变更另 3 个模块（usage-service / menu-ui / app-scheduler）共同实现在**同一个 SwiftPM 单二进制**中。模块是逻辑职责边界。本 HLD 聚焦 account-credentials 的职责层面（账号库 / Keychain 生效凭据 / OAuth 导入 / 切换），共享的进程/构建/持久化顶层策略见 §2；其余模块各自 HLD 描述其层面。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| App 名称 | Claude Swap Menu（模块：account-credentials） |
| 目标平台 | macOS |
| 实现语言 / 框架 | Swift 6.2 + AppKit（SwiftPM 单二进制，无 Xcode） |
| 发布渠道 | 本地构建手工组装最小 `.app` + ad-hoc codesign（CommandLineTools 自带 codesign） |
| 对外职责 | 管理多账号 OAuth 凭据：本地账号库增删、内置 PKCE 登录导入新账号、一键切换生效凭据 |
| 主要后端依赖 | Claude OAuth（authorize `claude.com/cai/oauth/authorize` + token `platform.claude.com/v1/oauth/token`）；macOS Keychain（service `Claude Code-credentials`） |

---

## 2. 技术上下文（必填）

| 维度 | 决策 | 备注 |
|:--- | :--- | :--- |
| 语言 / SDK 版本 | Swift 6.2（swift-tools-version 6.2） | 本机 `swift --version` 确认 |
| 最低支持系统版本 | macOS 13（Ventura）+ | NSStatusItem / NSMenu / async-await 成熟 |
| 构建工具 | Swift Package Manager（`swift build`）+ build 后组装 `.app` 脚本 | 无 Xcode |
| 本地持久化方案 | JSON 文件（账号库 `accounts.json`，0600 权限） | 敏感凭据存账号库而非 Keychain；Keychain 仅存「生效凭据」 |
| 生效凭据存储 | macOS 登录 Keychain generic-password（service `Claude Code-credentials`，account=$USER） | 由 Claude Code 创建，本模块 read-modify-write |
| 云同步方案 | 无 | 与 PRODUCT 边界一致 |
| 网络库 | URLSession（OAuth 授权码 + token 交换） | |
| CI / CD | 无（本地工具） | |

---

## 3. 状态管理架构（必填）

> AppKit（非 SwiftUI）。状态容器用轻量 `@MainActor final class` + Combine/闭包回调；菜单栏 UI 由 NSStatusItem/NSMenu 直接驱动。

### 3.1 状态层级

```
[全局状态]     AppCoordinator（进程级：当前账号、账号库镜像、协调各模块）
    │
[模块状态]     CredentialStore（账号库 + 生效凭据读写状态）
    │
[瞬态]         导入流程状态机（idle / awaitingBrowser / exchanging / done / failed）
```

### 3.2 状态容器职责（本模块相关）

| 层级 | 容器类型 | 职责 | 生命周期 |
|:--- | :--- | :--- | :--- |
| 全局 | `AppCoordinator` | 持有各模块引用、派发用户操作、维护当前账号标记 | App 生命周期 |
| 模块 | `CredentialStore` | 账号库 CRUD、生效凭据 read-modify-write、导入流程编排 | App 生命周期 |
| 瞬态 | 导入流程状态机 | 单次 PKCE 导入的生命周期与错误状态 | 单次导入 |

### 3.3 单向数据流

```
用户操作(导入/切换/删除) → CredentialStore.action() → 更新账号库 + 生效凭据
                                │
                     副作用(OAuth/Keychain 子进程) → 结果回写状态 → 通知 menu-ui 刷新
```

---

## 4. 导航架构（必填）

> account-credentials 本身不拥有导航视图；其功能由 menu-ui 在下拉面板中触发（导入入口、账号行切换）。此处记录与本模块相关的呈现约定。

### 4.1 导航方案选型

| 字段 | 内容 |
|:--- | :--- |
| 主导航结构 | NSMenu 下拉菜单（menu-ui 拥有） |
| 导航实现 | NSMenu + NSMenuItem + 闭包 action |
| Deep Link | OAuth 导入期临时占用 loopback URL（`http://127.0.0.1:<port>/callback`）作为回调，非 App deeplink |

### 4.2 本模块相关呈现

```
[下拉面板]
  ├─ 账号行（账号名 + 当前标记 + 切换项）  ← 本模块提供数据 + 接收切换
  ├─ [导入账号…]  ← 触发本模块 PKCE 流程
  └─ [删除…]  ← 触发本模块删除（受 EC-03 保护）
[模态（导入进行中）]：状态提示（等待浏览器授权 / 正在换码 / 成功 / 失败）
```

---

## 5. 内存管理规则（必填）

| 场景 | 规则 |
|:--- | :--- |
| 闭包引用 self | `[weak self]` 防循环引用（AppKit + closure 常见） |
| OAuth loopback 监听 | 导入结束即关闭 HTTP 监听 + 释放，不长驻端口 |
| Process（security 子进程） | 每次 read/write 新建、用完即释放；管道读完即关 |
| 大对象 | 无（账号库极小） |

**内存泄漏检测：** 依赖 Instruments（如有）或开发期 Xcode Memory Graph（本机无 Xcode，靠代码纪律 + 长跑观察）。

---

## 6. 并发模型（必填）

### 6.1 线程规则

| 操作类型 | 执行线程 | 规则 |
|:--- | :--- | :--- |
| UI 更新 / 状态写入 | 主线程（`@MainActor`） | 所有账号库镜像、当前账号标记修改在主线程 |
| Keychain 子进程读写 | 后台线程 | `Task.detached` 或后台队列执行 `Process`，结果回主线程 |
| OAuth token 交换 / loopback 监听 | 后台线程 | URLSession 异步 + 后台监听；UI 状态主线程更新 |
| 账号库 JSON 文件读写 | 后台线程 | 避免阻塞主线程 |

### 6.2 并发安全规则

- 账号库镜像只在主线程修改；后台读写完成后用 `await MainActor.run` 回写。
- 同一账号的导入与切换不并发（操作互斥：用户操作串行化）。
- Keychain 写操作串行化（避免 read-modify-write 竞态：用 actor 或队列串行化本模块对 Keychain 的访问）。

---

## 7. 网络层架构（必填）

### 7.1 网络层选型（本模块仅 OAuth）

| 字段 | 内容 |
|:--- | :--- |
| 网络库 | URLSession |
| 序列化 | Codable（JSON） |
| 认证方式 | OAuth2 PKCE 授权码 + RFC 8252 loopback 回调 |
| authorize URL | `claude.com/cai/oauth/authorize`（公开 client_id `9d1c250a-…`） |
| token URL | `platform.claude.com/v1/oauth/token` |
| 超时配置 | 连接 10s / 读取 15s |

### 7.2 请求 / 响应处理

| 拦截器/环节 | 用途 |
|:--- | :--- |
| PKCE code_verifier/code_challenge | 导入流程生成，authorize 带 challenge、token 带 verifier |
| state | 防 CSRF，回调校验 |
| loopback 回调服务 | 监听 `127.0.0.1:<port>/callback` 接收 authorization code |
| 错误统一处理 | OAuth 失败 / 超时 / 用户拒绝 → 导入状态机置 failed，账号库不变（EC-01） |

> **合规声明（依研究结论）**：OAuth authorize/token 仅带 PKCE + state + code 公开参数，**不伪造任何客户端请求头**（不伪装 axios/x-stainless/UA）。安全边界无冲突。

### 7.3 离线与缓存策略（适用时填）

| 策略 | 说明 |
|:--- | :--- |
| 导入需联网 | 无网时导入入口禁用并提示；切换/删除/本地库 CRUD 离线可用（NFR-04） |

---

## 8. 本地持久化策略（必填）

| 数据类型 | 存储方案 | 说明 |
|:--- | :--- | :--- |
| 账号库（accounts.json） | `~/Library/Application Support/ClaudeSwapMenu/accounts.json`，0600 | 各账号 accessToken/refreshToken/expiresAt/account_id/套餐/标记；敏感 |
| 生效凭据 | macOS Keychain generic-password（service `Claude Code-credentials`） | read-modify-write，保留 mcpOAuth 等 sibling |
| Keychain 访问方法 | `/usr/bin/security` 子进程（非 Security.framework 直连） | 研究结论：无签名二进制下 authorization 首弹永久生效；写入经 `security -i` stdin（token 不入 argv） |
| 用户偏好 | UserDefaults（显式 suiteName `com.cgy.claudeswapmenu`） | 不放敏感数据 |

> **read-modify-write 细节（依研究）**：Keychain item 把 `claudeAiOauth` 与 `mcpOAuth` 共存于一个 JSON blob；切换时读出完整 blob → 仅替换 `claudeAiOauth`（及账号级 key）→ 保留 mcpOAuth → 整体写回。读失败时降级为只写 login 并向用户告警（可能需重登 MCP）。读首次授权弹框纳入首启引导。

---

## 9. 云同步与离线策略（适用时填）

不适用（无云同步，与 PRODUCT 边界一致）。

---

## 10. 扩展点与权限声明（必填）

| 权限 / 扩展 | 用途 | 申请时机 |
|:--- | :--- | :--- |
| Keychain 读取授权（首弹） | 读 `Claude Code-credentials` item | 首次读取（切换/刷新当前账号时）；引导用户「Always Allow」 |
| 网络出站（OAuth + usage） | 导入账号、usage 查询 | 用户触发导入/刷新时 |
| loopback 本地端口监听 | OAuth 回调 | 导入进行中临时占用 |
| 浏览器打开授权页 | OAuth 授权 | 导入进行中 |

---

## 11. 安全设计（必填）

| 威胁 | 防御措施 |
|:--- | :--- |
| 敏感凭据明文 | 账号库 0600；token 不入 `security` argv（经 stdin）；不写日志 |
| 授权 give-away 被滥用 | OAuth 带_PKCE+state；loopback 仅 127.0.0.1；监听短生命周期 |
| 伪造客户端指纹 | 明确不做：不伪装 axios/x-stainless/UA（与研究结论一致，OAuth 端点不需伪造） |
| Keychain sibling 误踢 | 切换强制 read-modify-write 保留 mcpOAuth；读失败降级时明确告警 |
| 切换半成功 | 切换失败时生效凭据保持不变（EC-02），不产生半替换 |
| 路径遍历 | 账号库路径固定在应用支持目录，拒绝外部输入路径 |

---

## 12. 观测与运维（必填）

### 质量目标

| 指标 | 目标值 | 说明 |
|:--- | :---: | :--- |
| 账号库/状态读取延迟 | ≤ 0.5 s | 来源 spec NFR-01 |
| 崩溃率 | ≥ 99% sessions | 长跑菜单栏常驻 |
| 切换操作完成 | ≤ 1 s（不含 OAuth 导入） | Keychain read-modify-write |

### 崩溃与错误收集

| 维度 | 方案 |
|:--- | :--- |
| 崩溃收集 | 本地日志（无第三方上报，本地工具） |
| 性能监控 | 开发期手动观察 + 日志 |
| 用户行为分析 | 无 |

### 日志与追踪

| 维度 | 方案 |
|:--- | :--- |
| 设备日志 | `os_log`，Debug 详细 / Release Error+；**不含 token/敏感凭据** |
| OAuth 流程日志 | 仅记录阶段（授权页打开/换码成功/失败原因），不记录 code/verifier/token |
| Keychain | 不记录凭据内容；只记录操作结果（成功/失败/errSecItemNotFound 等） |

### 健康检查

| 检查项 | 判定条件 | 失败行为 |
|:--- | :--- | :--- |
| 账号库可读写 | 启动加载 accounts.json 成功 | 提示用户初始化/重置，不崩 |
| Keychain 可访问 | 首次读授权能完成 | 引导用户授权；离线仍可查库 |

---

## 13. 失败模式与降级（必填）

| 失败场景 | 影响 | 降级策略 | 恢复方式 |
|:--- | :--- | :--- | :--- |
| OAuth 导入被用户取消/授权失败 | 账号库不变 | 状态机置 failed，提示用户（EC-01） | 用户重新触发导入 |
| Keychain 读取失败（锁定/headless） | 无法 read-modify-write | 切换降级为仅写 login 并告警「可能需重登 MCP」 | 解锁 Keychain 后恢复 |
| Keychain 切换写入失败 | 可能产生不一致 | 保持原生效凭据不变（EC-02），提示失败不半替换 | 用户重试/检查 Keychain |
| 删除当前生效账号 | 可能失去可用账号 | 阻止删除或要求先切换（EC-03） | 用户先切到另一账号 |
| 某账号授权已失效 | 该账号标记需重登 | 标记「需重新登录」（FR-06/EC-04） | 重新导入该账号 |
| 网络长期中断 | 导入不可用 | 切换/删除/本地 CRUD 仍可用（NFR-04） | 网络恢复后导入可用 |

---

## 附：架构方向探索（步骤 2.2 记录）

方向由研究锁定，无对等分叉：**单体单进程 AppKit 菜单栏 app**（PRODUCT 已定 Swift+AppKit 单二进制）。同步为主，低频后台定时刷新由 app-scheduler 负责。无微服务/独立后端。关键子方向由 research 决定：Keychain 用 `/usr/bin/security` 子进程（非 Security.framework）；导入用 PKCE 授权码+loopback（非 device flow）。详见 `research.md`。
