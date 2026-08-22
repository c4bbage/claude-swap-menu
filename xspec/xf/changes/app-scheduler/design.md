---
title: "app-scheduler — 原生 App 模块设计"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# app-scheduler 模块设计（Design）

> 本模块与其余 3 模块同处单一 SwiftPM target。本 design 聚焦 app-scheduler 内部：低频刷新调度、指数退避、状态判断、手动刷新、V2 自动切换 gate 预留。MVP 不实现切换触发（PRODUCT 排除项）。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| 模块名称 | AppScheduler |
| 所属 App | Claude Swap Menu |
| 职责一句话 | 周期性低频驱动各账号用量刷新 + 查询失败指数退避 + 归纳账号/当前账号状态结论 |
| 涉及视图 | 无（后台调度，数据/状态供 menu-ui） |
| 上游依赖 | usage-service（fetchUsage）、account-credentials（账号列表/当前账号） |

### 1.2 模块职责边界

**负责：** 定时 tick、退避表、状态归纳（UsageState/ActiveState）、手动刷新入口、V2 gate 预留接口
**不负责：** 实际网络/缓存（usage-service）、读写 Keychain/切换（account-credentials，MVP 不触发）、UI（menu-ui）

---

## 2. 设计决策（含理由与备选）

| 决策点 | 选择 | 备选 | 理由 |
|:--- | :--- | :--- | :--- |
| 定时机制 | `Task` + `Task.sleep` 周期循环（actor 内） | DispatchSourceTimer / Timer | async/await 结构化并发，取消干净；macOS 13+ 成熟 |
| 默认间隔 | 10 分钟（600s），可关 | 更短 | 低频降风控（PRODUCT 安全设计）；用户可关（FR-02） |
| 退避策略 | 连续失败指数退避（×2）有上限（默认 30 分钟），成功恢复常规 | 固定重试 | 避免密集请求触发风控（spec FR-03/EC-02） |
| 状态归纳口径 | shortWindow.usedPercent ≥ 阈值→紧张，<→充足，无数据→noData | 含 longWindow | 短窗口最先耗尽、决定"是否需切"；长窗口供展示 |
| 阈值 | 默认 0.8，UserDefaults 可配 | 固定 | NFR-04 可配置 |
| 手动刷新 | `refreshNow()` 不受退避约束 | 受退避 | spec EC-04 立即响应 |
| 并发隔离 | 单账号失败不影响其他账号 | 全局停止 | spec NFR-02 |
| 自动切换 gate | MVP 仅预留接口+配置位，不触发切换 | 实现 | PRODUCT V2 排除；避免误触发 |

---

## 3. 组件结构

```mermaid
graph TD
  SCH[AppScheduler 模块]
  SCH --> ENG[SchedulerEngine actor: tick循环/退避表/开关]
  SCH --> BACK[BackoffTracker 每账号连续失败计数+下次时间]
  SCH --> STATE[StateClassifier 状态归纳]
  SCH --> GATE[AutoSwitchGate V2预留 disabled by default]
  ENG -->|触发每账号| USG[usage-service.fetchUsage]
  ENG -->|读账号列表/当前| ACC[account-credentials]
  STATE -->|消费| SNAP[UsageSnapshot快照]
  STATE -->|产出| US[UsageState/账号]
  STATE -->|产出| AS[ActiveState/当前账号->menu-ui]
  GATE -.V2.-> ACC
```

| 组件 | 职责 |
|:--- | :--- |
| `SchedulerEngine` (actor) | tick 循环、开关/间隔、调用 usage-service、写退避表、回写 AppCoordinator |
| `BackoffTracker` | 每 accountId 连续失败计数 + 下次允许时间；成功清零 |
| `StateClassifier` | 按 snapshot 归纳 UsageState（充足/紧张/noData）+ 当前账号 ActiveState |
| `AutoSwitchGate` | V2 预留：接 StateClassifier 输出 + 阈值配置 → 默认 disabled，MVP 不调用 account-credentials 切换 |

---

## 4. 关键流程

### 4.1 自动刷新 tick（含退避）

```mermaid
sequenceDiagram
  participant E as SchedulerEngine
  participant B as BackoffTracker
  participant U as usage-service
  participant C as AppCoordinator
  participant S as StateClassifier
  loop 每 interval（若开启）
    E->>B: 各账号 nextAllowedTime
    E->>U: 并发 fetchUsage(到达allowed的账号)
    alt 成功
      U-->>E: fresh 快照
      E->>B: 清零该账号失败计数
      E->>C: 回写镜像
    else 失败
      U-->>E: 失败（降级结果/无数据）
      E->>B: 计数+1 → 下次=now+min(base*2^count, cap)
      E->>C: 回写（旧/无数据）镜像
    end
    E->>S: 归纳各账号UsageState + ActiveState
    S-->>C: 状态结论 -> menu-ui着色
  end
```

### 4.2 退避状态机（每账号）

```mermaid
stateDiagram-v2
  [*] --> Normal: 失败计数0/常规间隔
  Normal --> Backoff: 查询失败
  Backoff --> Backoff: 连续失败(间隔×2, 上限cap)
  Backoff --> Normal: 成功(清零, 恢复常规)
  Normal --> [*]: 关闭自动刷新
  Backoff --> [*]: 关闭自动刷新
```

### 4.3 手动刷新（不受退避）

```mermaid
sequenceDiagram
  participant UI as menu-ui
  participant E as SchedulerEngine
  participant U as usage-service
  UI->>E: refreshNow()
  E->>U: fetchUsage(全部账号) 立即
  U-->>E: 结果(实时或降级)
  E->>E: 成功账号清零退避计数
  E-->>UI: 回写+状态归纳
```

> 退避中手动刷新不受约束（EC-04）。

### 4.3 当前账号 ActiveState 归纳

```mermaid
flowchart TD
  A[读当前账号 snapshot from 镜像] --> B{有snapshot且有效?}
  B -- 否 --> ND[ActiveState=noData]
  B -- 是 --> C{shortWindow.usedPercent >= 阈值?}
  C -- 是 --> R[ActiveState=紧张]
  C -- 否 --> G[ActiveState=充足]
```

---

## 5. 副作用与错误处理

| 操作 | 副作用 | 错误处理 |
|:--- | :--- | :--- |
| tick | 并发 fetchUsage（到达 allowed 的账号） | 某账号失败不影响其他（NFR-02） |
| 退避 | 更新计数/下次时间 | 连续失败放大到 cap，不无限密集 |
| 手动刷新 | 立即查询全部账号 | 不受退避约束 |
| 关闭自动刷新 | 取消 tick Task | 不残留（EC-01） |
| V2 gate | （MVP 不触发切换） | 默认 disabled |

---

## 6. 并发与线程

- `SchedulerEngine` 为 **actor**：串行化退避表/间隔/开关状态
- fetchUsage 经 usage-service（其内部后台）；结果回 `MainActor`（AppCoordinator/menu-ui）
- tick Task 用 `[weak self]`，关闭/退出即取消
- 手动刷新与 tick 不并发同账号（usage-service 去重）

---

## 7. 持久化要点（详见 data-model.md）

- UserDefaults（suiteName）：`autoRefreshEnabled`/`refreshIntervalSec`/`stateThreshold`
- 退避表不持久化（启动重置，避免长退避卡死）

---

## 8. 安全合规

- 默认低频（10min）+ 退避，规避风控
- 不批量刷新 token；只触发 usage 查询
- 不伪造请求头（usage-service 内 Bearer+标准 UA）

---

## 9. 验收映射

- AC-01 自动刷新开启到达间隔触发 → §4.1
- AC-02 关闭后不刷新 → §5(EC-01)
- AC-03 连续失败间隔变长+上限 → §4.2
- AC-04 成功后恢复常规 → §4.2 Backoff→Normal
- AC-05 状态充足/紧张/noData → §4.3
- AC-06 当前账号独立状态 → §4.3 ActiveState
- AC-07 退避期手动刷新立即 → §4.3 手动
