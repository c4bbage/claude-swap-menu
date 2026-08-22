---
title: "usage-service — 原生 App 模块设计"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# usage-service 模块设计（Design）

> 本模块与其余 3 模块同处单一 SwiftPM target。本 design 聚焦 usage-service 内部：用量查询、缓存读写、降级、新鲜度标识、失败分类。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| 模块名称 | UsageService |
| 所属 App | Claude Swap Menu |
| 职责一句话 | 按账号查用量快照（短/长窗口额度）、写本地缓存、失败降级返回旧数据 |
| 涉及页面 | 无（数据提供方，供 menu-ui 消费）|
| 上游依赖 | account-credentials（取 access_token）；Claude usage 端点 |

### 1.2 模块职责边界

**负责：** 单次 `fetchUsage(account)` → 实时查询 + 缓存写 + 降级返回；提供新鲜度标识；失败原因分类
**不负责：** 账号/凭据管理、UI、定时调度、频次决策（交 app-scheduler）

---

## 2. 设计决策（含理由与备选）

| 决策点 | 选择 | 备选 | 理由 |
|:--- | :--- | :--- | :--- |
| 缓存载体 | 单一 JSON `usage_cache.json`(0600) 按账号键存最近快照 | SQLite / 每账号一文件 | 数据量极小（账号数×1快照），JSON 足够、读写简单；hld §8 |
| 降级策略 | 实时失败 + 有缓存 → 返回旧缓存 + `fresh=false` + 旧时间戳 | 报错给上层 | spec FR-03/NFR-04，离线仍可展示 |
| 新鲜度标识 | 返回结构带 `fresh: Bool` + `fetchedAt` | 仅时间戳 | spec FR-04 需区分实时/降级 |
| 请求并发去重 | 同账号进行中则复用/返回旧缓存 | 允许并发同账号请求 | 避免重复打接口、降风控 |
| 失败分类 | 授权失效/网络不可用/账号不存在 | 统一 Error | spec FR-05(SHOULD)，上层针对性提示 |
| 客户端伪装 | 仅 Bearer + 标准 UA，不伪造 | 伪装 axios/x-stainless | 安全边界；usage 端点不需伪（研究课题2） |

---

## 3. 组件结构

```mermaid
graph TD
  USG[UsageService 模块]
  USG --> API[UsageApiClient URLSession+Bearer]
  USG --> CACHE[UsageCache JSON 读写/内存镜像]
  USG --> DEDUP[InFlight 去重表 accountId->Task]
  USG --> RES[UsageResult 构造 fresh标识+降级]
  API -->|GET Bearer| EP[api.anthropic.com usage]
  CACHE -->|0600| FILE[(usage_cache.json)]
```

| 组件 | 职责 |
|:--- | :--- |
| `UsageApiClient` | URLSession GET usage 端点，Bearer=account.access_token；解析 Codable → UsageSnapshot；超时 15s 连接 10s |
| `UsageCache` | usage_cache.json(0600) 读写 + 内存镜像；按 accountId 存最近快照 + fetchedAt |
| `InFlight 去重` | accountId → 进行中 Task；同账号并发复用或回旧缓存 |
| `UsageService`（入口） | `fetchUsage(account) async -> UsageResult`：编排查询/缓存/降级/新鲜度 |

---

## 4. 关键流程

### 4.1 fetchUsage 决策流（含降级）

```mermaid
flowchart TD
  A[fetchUsage account] --> B{同账号进行中?}
  B -- 是 --> C[复用Task或回旧缓存fresh=false]
  B -- 否 --> D[发起实时GET Bearer]
  D --> E{成功?}
  E -- 是 --> F[写缓存+内存镜像]
  F --> G[返回 UsageResult fresh=true 时间戳=now]
  E -- 否 --> H{本地有缓存?}
  H -- 是 --> I[返回旧缓存 fresh=false 时间戳=旧]
  H -- 否 --> J[返回 无数据 fresh=false 状态=noData]
  C --> K[返回结果]
```

### 4.2 数据流（调用方视角）

```mermaid
sequenceDiagram
  participant C as 调用方(menu-ui/app-scheduler)
  participant U as UsageService
  participant A as UsageApiClient
  participant CH as UsageCache
  C->>U: fetchUsage(account)
  U->>A: get(accessToken)
  alt 成功
    A-->>U: UsageSnapshot(短/长窗口)
    U->>CH: write(accountId, snapshot, now)
    U-->>C: Result(fresh=true, snapshot, now)
  else 失败+有缓存
    U->>CH: read(accountId)
    CH-->>U: 旧快照+旧时间戳
    U-->>C: Result(fresh=false, 旧snapshot, 旧时间戳)
  else 失败+无缓存
    U-->>C: Result(fresh=false, nil, noData状态)
  end
```

---

## 5. 副作用与错误处理

| 操作 | 副作用 | 错误处理 |
|:--- | :--- | :--- |
| 实时查询 | 一次 GET | 失败按因分类（授权/网络/账号不存在）→ 降级（EC-01/02/03） |
| 缓存写 | 写 usage_cache.json(0600) | 写失败：实时结果仍返回，标记缓存未更（EC-04），下次降级来源缺失 |
| 去重表 | 持 accountId→Task | Task 完成即移除 |

---

## 6. 并发与线程

- `@MainActor`：缓存内存镜像、去重表
- 后台 `Task`：URLSession、文件 IO
- 同 accountId 不重复请求（去重）；不同 accountId 可并发（但 app-scheduler 会低频限流）

---

## 7. 持久化要点（详见 data-model.md）

- `usage_cache.json`(0600)：`{version, entries:{accountId:{snapshot, fetchedAt}}}`
- access_token 不持久化于本模块（来自 account-credentials 内存）

---

## 8. 安全合规

- access_token 仅内存用于请求，不写 usage_cache、不入日志
- 不伪造客户端请求头（仅 Bearer + 标准 UA）

---

## 9. 验收映射

- AC-01 短/长窗口 → §4.1 解析 snapshot
- AC-02 成功后缓存更新 → §4.1 F/G
- AC-03 失败+有缓存回旧+时间戳 → §4.1 H/I
- AC-04 fresh 标识 → §4.1 G/I/J
- AC-05 失败+无缓存→无数据 → §4.1 J
- AC-06 离线→旧数据+时间戳 → §4.1 H/I
