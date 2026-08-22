---
title: "menu-ui — 原生 App 高层设计"
module_type: native-app
version: "0.1"
status: Draft
date: "2026-08-20"
---

# menu-ui 高层设计（HLD）

> **实现变更（2026-08-21）**：面板「导入账号」入口（PKCE 带外导入）已删除，见 `account-credentials/hld.md` 顶部说明与本模块 `task.md` US-3。下文涉及 OAuth loopback 回调的描述保留作历史记录。

> 与其余 3 模块同处一个 SwiftPM 单二进制。本 HLD 聚焦 menu-ui 职责层面（菜单栏状态图标 + 下拉面板展示 + 操作入口转发）。共享进程/构建顶层策略同 account-credentials HLD §2。**本模块的研究结论 `research.md` 直接决定了交付形态与自启动方式**（见 §2、§10）。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| App 名称 | Claude Swap Menu（模块：menu-ui） |
| 目标平台 | macOS |
| 实现语言 / 框架 | Swift 6.2 + AppKit（NSApplication / NSStatusItem / NSMenu / NSMenuItem） |
| 发布渠道 | 手工最小 `.app` bundle（`LSUIElement=true`）+ ad-hoc codesign（CommandLineTools 自带）|
| 对外职责 | 菜单栏常驻状态图标（绿/黄/红/灰）+ 下拉面板展示各账号用量与操作入口 |
| 主要后端依赖 | 无直接网络（消费 usage-service 缓存；操作转发 account-credentials / app-scheduler） |

---

## 2. 技术上下文（必填）

| 维度 | 决策 | 备注 |
|:--- | :--- | :--- |
| 语言 / SDK 版本 | Swift 6.2 | |
| 最低支持系统版本 | macOS 13+ | NSStatusItem/NSMenu/activation policy 成熟 |
| 构建工具 | SwiftPM（`swift build`）+ build 后组装 `.app` 脚本 | 无 Xcode |
| 交付形态 | 手工最小 `.app` bundle：`Contents/MacOS/<binary>` + `Contents/Info.plist`（CFBundleIdentifier + CFBundleExecutable + `LSUIElement=true` + `NSAppSleepDisabled=true`）+ `codesign -s - --force --deep` ad-hoc 签名 | **研究结论**：裸二进制能跑但 bundleID=NULL 致自启/defaults/App Nap 脆弱，不宜交付；最小 .app 一次性消除。codesign CommandLineTools 自带，无需 Xcode |
| 本地持久化方案 | UserDefaults（suiteName `com.cgy.claudeswapmenu`）；无结构化数据 | |
| 云同步方案 | 无 | |
| 网络库 | 无（本模块不发请求） | |
| 自启动 | LaunchAgent `~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist`（`RunAtLoad=true` + `KeepAlive={SuccessfulExit:false}`），指向 .app 内可执行文件绝对路径 | 研究结论：最稳健自启+崩溃重启；Sonoma+ 出现在「系统设置→登录项→允许在后台」 |

---

## 3. 状态管理架构（必填）

> AppKit（非 SwiftUI）。状态由 `AppCoordinator` 协调；menu-ui 持有 NSStatusItem / NSMenu 并按状态刷新。

### 3.1 状态层级

```
[全局状态]    AppCoordinator（当前账号标记、各账号用量快照镜像、调度状态）
    │
[页面/面板状态] MenuController（下拉面板展开/收起、操作进行中态、选中态）
    │
[组件状态]    NSStatusItem.button 图标/标题；NSMenuItem 临时态（展开时按需重建）
```

### 3.2 状态容器职责

| 层级 | 容器类型 | 职责 | 生命周期 |
|:--- | :--- | :--- | :--- |
| 全局 | `AppCoordinator` | 持有各模块、维护当前账号 + 用量镜像，触发刷新/切换 | App 生命周期 |
| 面板 | `MenuController` | 构建/重建 NSMenu 各账号行与操作入口、展示进行中态 | App 生命周期（菜单项每次展开按需刷新） |
| 组件 | NSStatusItem | 图标颜色 + 简短标题 | App 生命周期 |

### 3.3 单向数据流

```
用户操作(点击图标/选菜单项) → MenuController.action()
   → 转发给对应模块(切换→account-credentials / 刷新→app-scheduler / 导入→account-credentials)
模块结果回写 AppCoordinator → 更新菜单栏图标颜色 + 重建面板内容
```

---

## 4. 导航架构（必填）

### 4.1 导航方案选型

| 字段 | 内容 |
|:--- | :--- |
| 主导航结构 | NSMenu 下拉菜单（点状态图标展开） |
| 导航实现 | NSStatusItem.menu = NSMenu；NSMenuItem + #selector/闭包 |
| Deep Link | 无 URL Scheme；OAuth loopback 回调属 account-credentials 范畴 |

### 4.2 面板栈结构

```
[菜单栏状态图标]
   └─ [下拉面板]
          ├─ 当前账号摘要行（套餐 + 5h 余量）
          ├─ 分隔
          ├─ 账号列表（每行：账号名 + 当前标记 + 短/长窗口用量条 + 切换项）
          ├─ 分隔
          ├─ [导入账号…]   → account-credentials PKCE 流程
          ├─ [立即刷新]    → app-scheduler 手动刷新
          ├─ [设置…]      → 刷新开关等（UserDefaults）
          └─ [退出]

[模态/状态提示]：导入进行中/切换失败/刷新失败（NSMenu 内菜单项态或 NSAlert）
```

---

## 5. 内存管理规则（必填）

| 场景 | 规则 |
|:--- | :--- |
| 闭包引用 self | `[weak self]`（NSMenuItem action 闭包常见泄漏源） |
| NSStatusItem | 强持有于 MenuController（释放即消失），不重复创建 |
| NSMenu 重建 | 每次展开按需重建菜单项，旧项随 menu 替换释放 |
| AppCoordinator ↔ MenuController | 避免互相强引用循环；用 weak/协议回调 |

**内存泄漏检测：** Instruments（如有）+ 长跑观察；menu-ui 是常驻进程，泄漏敏感。

---

## 6. 并发模型（必填）

### 6.1 线程规则

| 操作类型 | 执行线程 | 规则 |
|:--- | :--- | :--- |
| UI 更新（图标/面板） | 主线程（`@MainActor`） | 所有 NSStatusItem/NSMenu 操作主线程 |
| 接收模块结果回写 | 主线程 | 模块后台任务结果用 `MainActor.run` 回主线程刷 UI |
| 展开/点击事件 | 主线程 | AppKit 事件循环天然主线程 |

### 6.2 并发安全规则

- 所有 NSStatusItem/NSMenu 操作在主线程（AppKit 严格要求）。
- 面板展开时如果数据镜像在更新，串行化刷新（重建菜单在主线程一次完成）。
- 避免在事件处理中启动不受管理的后台 Task；统一交 AppCoordinator/各模块。

---

## 7. 网络层架构（必填）

> menu-ui 不直接发起网络请求（无网络层）。用量数据来自 usage-service 缓存；导入/切换/刷新转交对应模块。

### 7.1 网络层选型

| 字段 | 内容 |
|:--- | :--- |
| 网络库 | 无（本模块不联网） |
| 数据来源 | usage-service 的 `UsageSnapshot`（含 fresh 标识 + 时间戳） |

### 7.3 离线与缓存策略（适用时填）

| 策略 | 说明 |
|:--- | :--- |
| 离线展示 | 直接读 usage-service 缓存镜像展示旧数据 + 时间戳（NFR-04） |
| 数据缺失 | 账号行「无数据」状态（EC-01） |

---

## 8. 本地持久化策略（必填）

| 数据类型 | 存储方案 | 说明 |
|:--- | :--- | :--- |
| 用户偏好（刷新开关/间隔） | UserDefaults（suiteName `com.cgy.claudeswapmenu`） | 与 app-scheduler 共享；suiteName 与可执行文件名解耦（研究建议） |
| 敏感数据 | 无（本模块不存凭据/用量文件） | |
| 大文件 | 无 | |

---

## 9. 云同步与离线策略（适用时填）

不适用。

---

## 10. 扩展点与权限声明（必填）

| 权限 / 扩展 | 用途 | 申请时机 |
|:--- | :--- | :--- |
| LaunchAgent 注册（`~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist`） | 开机自启 + 崩溃重启 | 用户在设置内开启「开机启动」时写 plist；出现在系统登录项列表 |
| 后台运行 | 菜单栏常驻 | 默认常驻 |
| 通知（V2）| 额度用尽提醒 | MVP 不用 |

> 自启动实现要点（研究结论）：AppDelegate 注册 `SIGTERM` dispatch source → `NSApp.terminate(nil)`，满足 launchd `KeepAlive` 对"非SuccessfulExit 退出即重启"与正常退出语义的约束。

---

## 11. 安全设计（必填）

| 威胁 | 防御措施 |
|:--- | :--- |
| 界面泄露凭据 | 菜单栏只显用量与账号名，不显 token；用量数值非凭据 |
| 切换误操作 | 切换前可显确认（避免误切）；失败提示清晰（EC-03） |
| 导入流程劫持 | OAuth loopback 限于 127.0.0.1；state 校验（属 account-credentials） |
| 路径遍历 | 不涉及文件路径输入 |

---

## 12. 观测与运维（必填）

### 质量目标

| 指标 | 目标值 | 说明 |
|:--- | :---: | :--- |
| 图标/面板响应延迟 | ≤ 200 ms | spec NFR-01 |
| 冷启动到图标出现 | ≤ 1 s | 菜单栏常驻体验 |
| 内存峰值 | ≤ 60 MB（常驻轻量） | 研究实测裸二进制 RSS≈44MB |
| 崩溃率 | ≥ 99% sessions | 常驻进程敏感 |

### 崩溃与错误收集

| 维度 | 方案 |
|:--- | :--- |
| 崩溃收集 | 本地日志（无第三方上报） |
| 性能 | 开发期观察 |
| 自重启 | LaunchAgent KeepAlive 崩溃后自动拉起 |

### 日志与追踪

| 维度 | 方案 |
|:--- | :--- |
| 设备日志 | `os_log`，Debug 详细/Release Error+ |
| 操作日志 | 记录用户操作类型（导入/切换/刷新）+ 结果，不记录凭据 |

### 健康检查

| 检查项 | 判定条件 | 失败行为 |
|:--- | :--- | :--- |
| NSStatusItem 创建成功 | 启动能拿到 statusItem.button | 失败则记错并尝试重建/提示 |
| .app bundle 完整 | 启动自我检查可执行在 bundle 内 | 缺失则提示用户重装 |

---

## 13. 失败模式与降级（必填）

| 失败场景 | 影响 | 降级策略 | 恢复方式 |
|:--- | :--- | :--- | :--- |
| 某账号用量缺失 | 该行无数值 | 「无数据」状态（EC-01） | 下次刷新成功 |
| 切换失败 | 当前标记错乱 | 显示失败提示，当前标记与生效账号保持不变（EC-03） | 用户重试 |
| 导入取消 | 半成品 | 关闭流程恢复面板，不产生账号（EC-02） | 用户重新导入 |
| 数据更新与展开竞态 | 选中项过期 | 面板刷新反映最新，不显过期选中（EC-04） | 自动 |
| 进程崩溃 | 菜单栏消失 | LaunchAgent KeepAlive 重启 | 自动 |
| App Nap 致刷新停滞 | 状态过时 | `NSAppSleepDisabled=true` + 后台 Timer（app-scheduler）保活 | 自动 |

---

## 附：架构方向探索（步骤 2.2 记录）

单体单进程 AppKit 菜单栏 app 的展示层。`research.md`（课题 R-001）锁定交付形态：裸二进制能跑但脆弱 → 手工最小 `.app` bundle（`LSUIElement=true`）+ ad-hoc codesign + LaunchAgent 自启保活，全程不需 Xcode。AppDelegate 须处理 SIGTERM 满足 launchd 约束。UserDefaults 显式 suiteName 解耦可执行文件名。
