---
title: "app-scheduler 原生 App 任务清单"
module_type: native-app
status: draft
date: "2026-08-20"
---

# app-scheduler 原生 App 任务清单

## 文档信息

| 属性 | 内容 |
| :--- | :--- |
| **所属变更** | CHG-20260820-001 |
| **模块名称** | app-scheduler |
| **模块类型** | native-app |
| **创建时间** | 2026-08-20 |
---

## 任务格式

```
- [x] T{NNN} [P?] {优先级} 任务描述（含具体文件路径）
  depends: T{NNN}, T{NNN}@{other-module}
```

> 跨模块依赖遵循 PRODUCT.md：app-scheduler → usage-service（接口调用，触发刷新）、app-scheduler → account-credentials（接口调用，账号列表/当前；MVP 不触发切换）。`@usage-service`/`@account-credentials` 合法。

---

## 阶段 1：环境与基础

- [x] T001 [P] P0 建模块源文件目录 `Sources/AppScheduler/`
- [x] T002 [P] P0 定义类型 `Sources/AppScheduler/Models.swift`：`UsageState`(.sufficient/.tight/.noData)、`ActiveState`、`BackoffEntry`(accountId/consecutiveFailures/nextAllowedAt/lastResult)；与 `app-scheduler/data-model.md §3` 一致
  depends: T001
- [x] T003 [P] P0 定义配置键读写 `Sources/AppScheduler/Config.swift`：UserDefaults suiteName `com.cgy.claudeswapmenu`；键 autoRefreshEnabled=true/refreshIntervalSec=600/backoffBaseSec=600/backoffCapSec=1800/stateThreshold=0.8/autoSwitchEnabled=false（MVP）/autoSwitchThreshold=0.9
  depends: T001

✓ 检查点：`swift build` 通过；类型与 data-model 对齐；配置可读写默认值

---

## 阶段 2：数据层

- [x] T010 P0 实现 `BackoffTracker` `Sources/AppScheduler/BackoffTracker.swift`：每账号 `onFailure`(计数+1, nextAllowedAt=now+min(base*2^count,cap)) / `onSuccess`(清零) / `shouldRefresh(accountId,now)`；**不持久化**（启动重置）；规约见 data-model §5
  depends: T002, T003
- [x] T011 P0 实现 `StateClassifier` `Sources/AppScheduler/StateClassifier.swift`：`classifyAccount(accountId, mirror)`→UsageState（短窗口 usedPercent<阈值→充足；≥阈值→紧张；无数据→noData）；`classifyActive(mirror,currentId)`→ActiveState；阈值来自 Config；algorithm 见 data-model §4
  depends: T010@account-credentials, T002, T003

✓ 检查点：退避计算正确；状态归纳口径与 data-model 一致

---

## 阶段 3：功能实现（按 spec 用户故事）

### US-1 (P0)：低频自动刷新
**目标**：自动刷新开启时按默认间隔触发各有效账号 fetchUsage
**独立验证**：到间隔触发刷新；可关闭
**对应 AC**：AC-01、AC-02

- [x] T020 P0 实现 `SchedulerEngine`（actor）`Sources/AppScheduler/SchedulerEngine.swift`：tick 循环 `Task`+`Task.sleep(interval)`；每 tick 读 account-credentials.listAccounts/currentId（经 T021 桥接，指向 account-credentials T010）→ 对 shouldRefresh 的账号并发调 usage-service.fetchUsage（经 T022 桥接，指向 usage-service T021）→ 成功清零退避/失败 onFailure → 回写 AppCoordinator 镜像；用 `[weak self]` 可取消
  depends: T010, T011, T021, T022
- [x] T021 [P] P0 实现取账号列表/当前桥接 → `account-credentials.listAccounts()/currentId`（契约 §1.1；目标 account-credentials T010）
  depends: T010@account-credentials, T002
- [x] T022 [P] P0 实现触发刷新桥接 → `usage-service.fetchUsage(accountId:)`（契约 usage-service §1；目标 usage-service T021）
  depends: T021@usage-service, T002
- [x] T023 P0 实现开关与启停 `start()/stop()`：autoRefreshEnabled=false 时不启动/取消 tick（EC-01）；autoSwitchEnabled 恒 false（MVP 不触发切换，gate 预留接口不调用）
  depends: T020, T003

✓ 检查点：开启到间隔触发刷新；关闭后不刷新（AC-01/02）

### US-2 (P0/P1)：退避重试
**目标**：连续失败放大间隔至上限；成功恢复常规
**独立验证**：失败后下次间隔更长且有上限；成功后恢复
**对应 AC**：AC-03、AC-04

- [x] T030 P0 接入退避：SchedulerEngine 失败账号经 BackoffTracker.onFailure → 下次 tick shouldRefresh=false 直到 nextAllowedAt；cap 约束（EC-02）
  depends: T020, T010
- [x] T031 P0 成功恢复：账号成功→BackoffTracker.onSuccess → 下次恢复常规间隔
  depends: T030

✓ 检查点：连续失败间隔变长+上限；成功恢复常规（AC-03/04）

### US-3 (P0)：状态判断 + 手动刷新
**目标**：产出账号/当前账号状态结论；手动刷新不受退避约束
**独立验证**：状态结论供图标着色；退避期手动刷新立即执行
**对应 AC**：AC-05、AC-06、AC-07

- [x] T040 P0 实现状态产出与推送：tick 后经 StateClassifier 归纳各账号 UsageState + ActiveState → 通过 `activeState: AsyncStream<ActiveState>` + `usageState(for:)` 暴露（契约 §1）供 menu-ui/AppCoordinator
  depends: T011, T020
- [x] T041 P0 实现 `refreshNow() async`：立即对所有账号调 fetchUsage，忽略 shouldRefresh（EC-04）；成功账号清零退避
  depends: T020, T022

✓ 检查点：状态结论产出且可订阅；退避期手动刷新立即执行（AC-05/06/07）

---

## 阶段 4：集成与收尾

- [x] T090 P1 与 menu-ui 联调：`refreshNow/activeState/usageState/autoRefreshEnabled/refreshIntervalSec`（契约 app-scheduler/contracts.md §1）
  depends: T040, T041, T023
- [x] T099 P0 安全自查：默认低频+退避规避风控；不伪造请求头（委托 usage-service）；MVP 不触发 account-credentials 切换（autoSwitchEnabled=false）
  depends: T023, T041

✓ 检查点（阶段4）：menu-ui 调用接口契约通过；安全自查通过

---

## 任务统计
总数：15
P0: 14（T001,T002,T003,T010,T011,T020,T021,T022,T023,T030,T031,T040,T041,T099）
P1: 1（T090）
P2: 0
跨模块 @ 依赖：T010@account-credentials、T021@usage-service（方向均合法，见本文 T011/T021/T022 depends）
