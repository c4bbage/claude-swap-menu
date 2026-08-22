---
title: "menu-ui — 原生 App 模块设计"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# menu-ui 模块设计（Design）

> **实现变更（2026-08-21）**：「导入账号」（PKCE 带外导入）入口已删除，见 `account-credentials/hld.md` 顶部说明。下文状态机中 `importAccount` 相关转移保留作历史记录，当前唯一导入入口是「导入当前 CC 会话」（`importCurrentSession`）。

> 本模块与其余 3 模块同处单一 SwiftPM target。本 design 聚焦 menu-ui 内部：菜单栏状态项、下拉面板构建、配色规则、操作转发、交付形态（.app 组装）、自启动。研究结论见 `research.md`（课题 R-001）。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| 模块名称 | MenuUI |
| 所属 App | Claude Swap Menu |
| 职责一句话 | 菜单栏常驻状态图标（绿/黄/红/灰）+ 下拉面板展示各账号用量与操作入口转发 |
| 涉及视图 | NSStatusItem + NSMenu 下拉面板（账号列表/导入/切换/立即刷新/设置/退出） |
| 上游依赖 | usage-service（用量快照）、account-credentials（账号列表/导入/切换）、app-scheduler（刷新/状态结论） |

### 1.2 模块职责边界

**负责：** 图标着色、面板构建与重建、操作入口转发、交付形态与自启动
**不负责：** 用量查询/缓存、凭据/导入/切换底层、定时调度（均转发对应模块）

---

## 2. 设计决策（含理由与备选）

| 决策点 | 选择 | 备选 | 理由（研究 R-001） |
|:--- | :--- | :--- | :--- |
| 菜单栏运行时 | `NSApplication.shared` + `setActivationPolicy(.accessory)` + `NSStatusItem` + `app.run()` | 多窗口 app | 菜单栏 accessory 体验，PRODUCT 定位 |
| 交付形态 | 手工最小 `.app` bundle（`LSUIElement=true`+`NSAppSleepDisabled=true`）+ `codesign -s - --force --deep` ad-hoc | 裸二进制 | 裸二进制 bundleID=NULL 致自启/defaults/AppNap 脆弱；最小 .app 一次性消除。研究 R-001 |
| 自启动 | LaunchAgent `RunAtLoad=true`+`KeepAlive={SuccessfulExit:false}`，程序指向 .app 内可执行文件绝对路径 | SMAppService / 登录项面板 | SMAppService 需 Xcode notarytool；LaunchAgent 不需 Xcode、最稳健+崩溃重启。研究 R-001 |
| SIGTERM 处理 | AppDelegate 注册 `SIGTERM` dispatch source → `NSApp.terminate(nil)` | 默认信号行为 | 满足 launchd KeepAlive 对退出语义约束。研究 R-001 |
| 构建产物 | SwiftPM build 后用 shell 脚本组装 .app + ad-hoc 签名 | Xcode 工程 | 本机无 Xcode，CommandLineTools 自带 codesign |
| LaunchAgent 安装 | 独立「安装/卸载」命令，不在 build 自动写 `~/Library/LaunchAgents` | build 内自装 | build 与系统修改分离（detail 决策5） |
| 面板重建 | 每次展开按需重建 NSMenuItem（无 SwiftUI） | 缓存菜单项长驻 | 数据随时变，按需重建保证新鲜；NSMenu 成本低 |
| UserDefaults 域 | 显式 suiteName `com.cgy.claudeswapmenu` | 默认域 | 与可执行文件名解耦（研究建议） |

---

## 3. 组件结构

```mermaid
graph TD
  MUI[MenuUI 模块]
  MUI --> STA[StatusItemController NSStatusItem+button 着色]
  MUI --> MEN[MenuController NSMenu 构建/重建/转发]
  MUI --> APPB[AppBundleAssembler 组装最小.app+签名]
  MUI --> LNA[LaunchAgentInstaller 安装/卸载 plist]
  MUI --> SIG[SIGTERMHandler dispatch source->NSApp.terminate]
  STA -->|读取| AC[AppCoordinator: 当前账号ActiveState]
  MEN -->|转发| MOD[account-credentials/app-scheduler]
  APPB -->|shell| Pkg[.app: Contents/MacOS+Info.plist+codesign]
  LNA -->|写/删| PLIST[~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist]
```

| 组件 | 职责 |
|:--- | :--- |
| `StatusItemController` | 持有 NSStatusItem，按 ActiveState 设图标颜色/标题 |
| `MenuController` | NSMenu 构建：当前账号摘要行、账号列表（用量条+当前标记+切换）、分隔、导入/立即刷新/设置/退出；点击转发 |
| `AppDelegate` | 注册 SIGTERM handler、启动协调器、`setActivationPolicy(.accessory)` |
| `AppBundleAssembler` | build 后 shell：拼 `Contents/MacOS/<bin>`+`Info.plist`+ad-hoc codesign |
| `LaunchAgentInstaller` | 安装/卸载命令写删 plist |

---

## 4. 关键流程

### 4.1 启动 → 菜单栏就绪

```mermaid
sequenceDiagram
  participant L as launchd/用户
  participant A as AppDelegate
  participant C as AppCoordinator
  participant S as StatusItemController
  participant SCH as app-scheduler
  participant M as MenuController
  L->>A: 进程启动
  A->>A: setActivationPolicy(.accessory)
  A->>A: 注册 SIGTERM dispatch source -> NSApp.terminate
  A->>C: 初始化协调器(加载账号库/缓存镜像)
  C->>S: 创建 NSStatusItem + 初始图标(灰)
  C->>SCH: 启动低频刷新(若开启)
  SCH-->>C: 首次刷新结果(可降级旧缓存)
  C->>S: ActiveState -> 着色(绿/黄/红)
  C->>M: 预构建菜单
  A->>A: NSApp.run()
```

### 4.2 面板展开与操作转发

```mermaid
stateDiagram-v2
  [*] --> Idle: 状态项可见
  Idle --> Open: 点击图标
  Open --> Refreshing: 展开=按 AppCoordinator 镜像重建账号行/用量条
  Refreshing --> Interactive: 菜单就绪
  Interactive --> Switching: 选账号B「切换」-> account-credentials.applySwitch
  Interactive --> Importing: 点「导入」-> account-credentials.importAccount
  Interactive --> ManualRefresh: 点「立即刷新」-> app-scheduler.refreshNow
  Interactive --> Idle: 收起菜单
  Switching --> Idle: 结果回写->重建
  Importing --> Idle: 完成/取消->重建(EC-02)
  ManualRefresh --> Idle: 结果回写->着色/重建
```

### 4.3 图标着色映射

```mermaid
flowchart TD
  S[AppCoordinator: ActiveState] --> C{状态?}
  C -- 充足 --> G[绿]
  C -- 紧张 --> R[红]
  C -- 无数据/无账号 --> GR[灰]
  C -- 操作进行中 --> Y[黄(短暂/加载态)]
```

> 状态结论由 app-scheduler 归纳；menu-ui 只消费 ActiveState。

---

## 5. 副作用与错误处理

| 操作 | 副作用 | 错误处理 |
|:--- | :--- | :--- |
| 展开面板 | 按需重建 NSMenuItem | 数据缺失→「无数据」行(EC-01) |
| 切换 | 转发 account-credentials | 失败→提示，当前标记不变(EC-03) |
| 导入 | 转发 account-credentials | 取消→恢复面板，无半成品(EC-02) |
| .app 组装 | build 后写 .app + 签名 | 失败提示，不产出损坏 .app |
| LaunchAgent 安装 | 写 ~/Library/LaunchAgents | 用户在系统登录项可见/可关 |
| 进程崩溃 | (LaunchAgent KeepAlive 自动重启) | 自动恢复 |

---

## 6. 并发与线程

- 所有 NSStatusItem/NSMenu 操作主线程（`@MainActor`）
- 模块结果回写用 `MainActor.run` 刷 UI
- AppDelegate 启动在主线程；SIGTERM dispatch source 回调中调 `NSApp.terminate`

---

## 7. 交付形态与自启动（详见 data-model.md 的 plist 结构）

### 7.1 最小 .app bundle 结构

```
ClaudeSwapMenu.app/
  Contents/
    MacOS/claude-swap-menu        ← swift build 产出的二进制
    Info.plist                    ← CFBundleIdentifier/CFBundleExecutable/LSUIElement/NSAppSleepDisabled
```
+ `codesign -s - --force --deep ClaudeSwapMenu.app`（ad-hoc，CommandLineTools 自带）

### 7.2 LaunchAgent plist（key 结构见 data-model.md §3）

`~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist`：`Label=com.cgy.claudeswapmenu`，`ProgramArguments=<.app/Contents/MacOS/claude-swap-menu 绝对路径>`，`RunAtLoad=true`，`KeepAlive={SuccessfulExit:false}`。

### 7.3 构建/安装命令（规约）

- `swift build -c release` → 二进制
- `scripts/package.sh` → 组装 .app + ad-hoc 签名（决策5：build 脚本只产 .app）
- `scripts/install-agent.sh` / `scripts/uninstall-agent.sh` → 写/删 LaunchAgent（决策5：独立命令）

---

## 8. 安全合规

- 菜单只显账号名/套餐/用量比例，不显 token/refresh_token
- 切换前可显确认（避免误切）；失败提示清晰
- .app ad-hoc 签名仅本地工具用，不上 App Store（PRODUCT 定位）

---

## 9. 验收映射

- AC-01 图标颜色随状态 → §4.3
- AC-02 点击展开账号数=库账号数 → §4.2 Refreshing
- AC-03 每行账号名+当前标记+短/长窗口 → MenuController 构建
- AC-04 导入入口 → §4.2 Importing
- AC-05 切换失败提示+标记不变 → §5(EC-03)
- AC-06 无数据行 → §5(EC-01)
- AC-07 操作失败文字提示 → §5
