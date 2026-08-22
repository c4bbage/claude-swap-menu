---
title: "usage-service — 模块接口契约"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# usage-service 接口契约（Contracts）

> 单二进制内部逻辑模块，无跨进程/对外 HTTP 契约。本文件记录供 app-scheduler / menu-ui 调用的进程内 Swift 接口，用于模块间对齐与依赖方向校验。依赖类型遵循 PRODUCT.md（app-scheduler/menu-ui → usage-service = 接口调用 / 数据共享）。

---

## 1. 对外接口（Swift API）

> 以 `actor UsageService` 暴露（串行化缓存镜像与去重表）。

| 方法 | 签名（规约） | 调用方 | 说明 |
|:--- | :--- | :--- | :--- |
| 查询用量 | `func fetchUsage(accountId: String) async -> UsageResult` | app-scheduler / menu-ui（手动刷新经 scheduler） | 实时查询→写缓存→结果；失败降级（见 data-model §4.1） |
| 读缓存 | `func cachedSnapshot(for accountId: String) -> (UsageSnapshot?, fetchedAt: Int64?)` | menu-ui | 不触发网络，直接读镜像（快速展示 + 降级时间戳） |

> menu-ui 平时读 `cachedSnapshot`（不触发请求）；用户点「立即刷新」经 app-scheduler.refreshNow → usage-service.fetchUsage。

### UsageResult

```swift
struct UsageResult {
  let accountId: String
  let snapshot: UsageSnapshot?      // nil = 无数据
  let fetchedAt: Int64              // 实际获取时间（实时=now；降级=旧时间戳）
  let fresh: Bool                   // true=本次实时成功；false=降级旧/无数据
  let status: UsageResultStatus     // .ok / .noData / .authFailed / .networkUnavailable / .accountNotFound
}
```

> UsageSnapshot 字段定义见 `usage-service/data-model.md §3`（tier/shortWindow/longWindow/usedPercent/resetsAt）。

---

## 2. 依赖方向校验（对齐 PRODUCT.md）

| 依赖方 | → usage-service | 类型 | 用途 | PRODUCT 声明一致？ |
|:--- | :--- | :--- | :--- | :---: |
| app-scheduler | fetchUsage | 接口调用 | tick/手动刷新触发查询 | ✓ |
| menu-ui | cachedSnapshot（数据共享）| 数据共享 | 读缓存快照展示 | ✓（PRODUCT: menu-ui→usage-service=数据共享） |

> usage-service 依赖 account-credentials.accessToken（PRODUCT 声明一致）。无反向依赖、无循环。
