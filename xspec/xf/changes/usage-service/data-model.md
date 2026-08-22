---
title: "usage-service — 原生 App 本地数据模型"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# usage-service 本地数据模型（Data Model）

> 定义用量缓存 JSON Schema、用量快照结构、usage 端点响应解析规约。只覆盖本模块缓存；账号库/account_id 见 account-credentials data-model。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| 所属 App | Claude Swap Menu |
| 模块 | usage-service |
| 持久化载体 | `usage_cache.json`(0600) |
| 敏感等级 | 中低（用量额度，非凭据；仍 0600 保护） |

---

## 2. usage_cache.json Schema

**路径**：`~/Library/Application Support/ClaudeSwapMenu/usage_cache.json`，`0600`。

```json
{
  "version": 1,
  "entries": {
    "acc-uuid-xxxx": {
      "snapshot": { /* UsageSnapshot */ },
      "fetchedAt": 1787240765262,
      "sourceFresh": true
    }
  }
}
```

| 字段 | 类型 | 必填 | 说明 |
|:--- | :--- | :---: | :--- |
| version | Int | 是 | schema 版本，当前 1 |
| entries | Map<String, CacheEntry> | 是 | accountId → 最近一次成功快照 |
| CacheEntry.snapshot | UsageSnapshot | 是 | 用量数据 |
| CacheEntry.fetchedAt | Int64(ms) | 是 | 该快照实际获取时间（降级展示时间戳来源） |
| CacheEntry.sourceFresh | Bool | 是 | 写入时是否 fresh（缓存里恒代表"当时实时"） |

> 缓存仅存**最近一次成功**快照/账号；不存历史趋势（PRODUCT V2 排除）。

---

## 3. UsageSnapshot 结构

```json
{
  "tier": "pro",
  "shortWindow": { "usedPercent": 82.0, "used": 80, "limit": 100, "resetsAt": 1787244000 },
  "longWindow":  { "usedPercent": 45.0, "used": 4500, "limit": 10000, "resetsAt": 1787800000 }
}
```

| 字段 | 类型 | 必填 | 说明 |
|:--- | :--- | :---: | :--- |
| tier | String? | 否 | 套餐（与 profile.subscriptionTier 可互校） |
| shortWindow | Window | 是 | 5 小时窗口 |
| longWindow | Window? | 否 | 7 天窗口；接口未返回时为 null（窗口缺失容错，见 task T020）|
| Window.usedPercent | Double | 是 | 已用百分比 **0–100**（与官方 statusline `rate_limits.*.used_percentage` 同口径；供 menu-ui 用量条 + app-scheduler 状态判断） |
| Window.used | Double? | 否 | 已用绝对值（如接口提供）|
| Window.limit | Double? | 否 | 上限绝对值 |
| Window.resetsAt | Int64(s)? | 否 | 窗口重置时刻，Unix epoch **秒**（与官方 statusline `resets_at` 同口径；注意与 OAuth.expiresAt 的毫秒不同）|

### 状态判断口径（供 app-scheduler 消费）

| 条件 | UsageState |
|:--- | :--- |
| snapshot 缺失/fetchedAt 超旧无数据 | `noData` |
| shortWindow.usedPercent < 阈值充足（默认 80） | `充足` |
| shortWindow.usedPercent ≥ 阈值紧张（默认 80） | `紧张` |

> 阈值默认 80，可配置（UserDefaults，app-scheduler 持有）；具体阈值在 app-scheduler design/data-model 细化，本模块只提供 usedPercent。

---

## 4. usage 端点响应解析规约（GET `/api/oauth/usage`，Bearer）

> 实际响应字段名/结构待实现期按接口确认；本 design 给出**目标映射规约**。若实际结构与下表不符，在实现期调整解析器，不改本层架构方向。

| 端点响应字段（规约映射） | → UsageSnapshot 字段 |
|:--- | :--- |
| 套餐标识 | tier |
| 5h 窗口 used/limit/reset_at | shortWindow.{used,limit,resetsAt,usedPercent} |
| 7d 窗口 used/limit/reset_at | longWindow.{used,limit,resetsAt,usedPercent} |
| usedPercent = used/limit×100（接口未直接给则本地算） | 各 Window.usedPercent |

> 解析容错：任一窗口缺失 → 该窗口字段 nil，snapshot 仍可返回（上层按部分缺失处理）。

---

## 5. 迁移策略

| 版本 | 迁移点 | 说明 |
|:--- | :--- | :--- |
| v1 → v2(未来) | schema 变更 | 启动自检迁移 |
| 缺失/损坏 | 解析失败 | 视为空缓存（不阻断 UI），重建 `{version:1,entries:{}}` |

---

## 6. 权限与安全

- `usage_cache.json` 0600；目录 0700
- 不缓存 access_token；缓存内容为用量额度（非凭据）
- 日志不记录用量数值以外的敏感项
