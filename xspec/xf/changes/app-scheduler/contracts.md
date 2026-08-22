---
title: "app-scheduler — 模块接口契约"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# app-scheduler 接口契约（Contracts）

> 单二进制内部逻辑模块，无跨进程/对外 HTTP 契约。本文件记录供 menu-ui 调用的进程内 Swift 接口与 AppCoordinator 集成，用于模块间对齐与依赖方向校验。依赖类型遵循 PRODUCT.md（menu-ui → app-scheduler = 接口调用）。

---

## 1. 对外接口（Swift API）

> 以 `actor AppScheduler` 暴露（串行化退避表/开关）。

| 方法/属性 | 签名（规约） | 调用方 | 说明 |
|:--- | :--- | :--- | :--- |
| 启动 | `func start()` | AppDelegate | 启动低频 tick（若 autoRefreshEnabled） |
| 手动刷新 | `func refreshNow() async` | menu-ui | 立即刷新全部账号，不受退避约束（EC-04） |
| 状态订阅 | `let activeState: AsyncStream<ActiveState>` | menu-ui（着色）/ AppCoordinator | 当前账号状态结论流 |
| 各账号状态 | `func usageState(for accountId: String) -> UsageState` | menu-ui | 每账号状态结论（充足/紧张/noData） |
| 开关/间隔 | `var autoRefreshEnabled: Bool; var refreshIntervalSec: Int` | menu-ui（设置项） | 读写 UserDefaults（共享 suiteName） |

### ActiveState / UsageState

```swift
enum UsageState { case sufficient, tight, noData }
typealias ActiveState = UsageState   // 当前账号的状态结论
```

> 状态判断口径见 `app-scheduler/data-model.md §4`（阈值默认 0.8，UserDefaults 可配）。

---

## 2. AppCoordinator 集成（事件流）

```mermaid
sequenceDiagram
  participant SCH as AppScheduler
  participant C as AppCoordinator
  participant UI as menu-ui
  SCH->>C: 用量结果回写镜像(每成功/失败)
  SCH->>C: 归纳 ActiveState/UsageState
  C->>UI: 推送状态更新(主线程)
  UI->>UI: 图标着色 + 菜单重建
  UI->>SCH: refreshNow()(用户手动)
```

---

## 3. 依赖方向校验（对齐 PRODUCT.md）

| 依赖方 | → app-scheduler | 类型 | 用途 | PRODUCT 声明一致？ |
|:--- | :--- | :--- | :--- | :---: |
| menu-ui | refreshNow/状态订阅/开关 | 接口调用 | 手动刷新触发 + 状态着色 + 设置 | ✓ |

> app-scheduler 依赖 usage-service（触发查询）与 account-credentials（账号列表/当前/V2 切换）（PRODUCT 声明一致）。MVP 不反向触发 account-credentials 切换（V2 gate disabled）。无循环。
