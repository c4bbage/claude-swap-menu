---
title: "app-scheduler — 原生 App 本地数据模型"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# app-scheduler 本地数据模型（Data Model）

> 定义 app-scheduler 持久化的配置键、运行时退避表/状态结论的内存结构。用量快照/账号库 schema 不在本模块。退避表不持久化（启动重置）。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| 所属 App | Claude Swap Menu |
| 模块 | app-scheduler |
| 持久化载体 | UserDefaults（suiteName `com.cgy.claudeswapmenu`，与 menu-ui 共享） |
| 运行时内存 | 退避表、状态结论（不持久化） |
| 敏感等级 | 低（无凭据） |

---

## 2. UserDefaults 配置键

| 键 | 类型 | 默认 | 说明 |
|:--- | :--- | :---: | :--- |
| `autoRefreshEnabled` | Bool | true | 自动刷新开关（FR-02） |
| `refreshIntervalSec` | Int | 600 | 默认间隔（10 min）；可配（NFR-04） |
| `backoffBaseSec` | Int | 600 | 退避基数（=默认间隔） |
| `backoffCapSec` | Int | 1800 | 退避上限（30 min） |
| `stateThreshold` | Double | 80 | 紧张阈值，0–100；usedPercent ≥ 此值→紧张 |
| `autoSwitchEnabled` | Bool | false | V2 自动切换开关（MVP 恒 false / gate 禁用） |
| `autoSwitchThreshold` | Double | 90 | V2 自动切换触发阈值，0–100（MVP 不消费） |

> suiteName 与 menu-ui 一致（`com.cgy.claudeswapmenu`）；menu-ui 设置项读写这些键，app-scheduler 消费。

---

## 3. 运行时内存结构（不持久化）

### 3.1 BackoffEntry（每账号）

| 字段 | 类型 | 说明 |
|:--- | :--- | :--- |
| accountId | String | 主键 |
| consecutiveFailures | Int | 连续失败次数 |
| nextAllowedAt | Int64(ms) | 下次允许刷新时间 = 上次失败时间 + min(base*2^count, cap) |
| lastResult | Result? | 最近一次结果（成功/失败原因） |

> 启动重置为「0 失败、立即可查」，避免长退避卡死。

### 3.2 UsageState（每账号状态结论）

```
enum UsageState { case sufficient, tight, noData }
```

| 取值 | 条件 |
|:--- | :--- |
| sufficient | snapshot 有效 且 shortWindow.usedPercent < stateThreshold |
| tight | snapshot 有效 且 shortWindow.usedPercent ≥ stateThreshold |
| noData | snapshot 缺失/fetchedAt 超旧无数据 |

### 3.3 ActiveState（当前账号状态结论）

同 UsageState 枚举，仅作用于 currentId 账号；供 menu-ui 图标着色（绿/红/灰）。

---

## 4. 状态判断算法（规约）

```
classifyAccount(accountId, mirror):
  snap = mirror.snapshot(accountId)
  if snap == nil or snap.invalid: return noData
  if snap.shortWindow.usedPercent >= stateThreshold: return tight
  return sufficient

classifyActive(mirror, currentId):
  if currentId == nil: return noData
  return classifyAccount(currentId, mirror)
```

> 阈值默认 0.8；用户可调（UserDefaults）。longWindow 只供展示，不进状态判断口径。

---

## 5. 退避算法（规约）

```
onFailure(accountId):
  e = backoff[accountId] ?? BackoffEntry(0, now, nil)
  e.consecutiveFailures += 1
  delay = min(backoffBaseSec * 2^e.consecutiveFailures, backoffCapSec)   // 实现须先封顶再乘，防整数溢出
  e.nextAllowedAt = now + delay*1000
  backoff[accountId] = e

onSuccess(accountId):
  backoff[accountId] = BackoffEntry(0, now, success)

shouldRefresh(accountId, now):
  e = backoff[accountId]
  return e == nil or now >= e.nextAllowedAt
```

> 手动 refreshNow 忽略 shouldRefresh（EC-04）；但仍调用 usage-service（其内部去重）。

---

## 6. 迁移策略

| 载体 | 迁移点 | 说明 |
|:--- | :--- | :--- |
| UserDefaults | 键变更 | 新键带默认值；删键忽略；suiteName 便于整体清理 |
| 退避表 | 不持久化 | 启动重置，无迁移 |

---

## 7. 权限与安全

- 无凭据存储；配置键非敏感
- 默认低频 + 退避 = 安全设计（规避风控）
