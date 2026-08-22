---
title: "usage-service 原生 App 任务清单"
module_type: native-app
status: draft
date: "2026-08-20"
---

# usage-service 原生 App 任务清单

## 文档信息

| 属性 | 内容 |
| :--- | :--- |
| **所属变更** | CHG-20260820-001 |
| **模块名称** | usage-service |
| **模块类型** | native-app |
| **创建时间** | 2026-08-20 |

---

## 任务格式

```
- [ ] T{NNN} [P?] {优先级} 任务描述（含具体文件路径）
  depends: T{NNN}, T{NNN}@{other-module}
```

> 跨模块依赖遵循 PRODUCT.md：usage-service → account-credentials（接口调用，取 access_token）。`@account-credentials` 引用合法。

---

## 阶段 1：环境与基础

- [x] T001 [P] P0 建模块源文件目录 `Sources/UsageService/`
- [x] T002 [P] P0 定义用量数据类型 `Sources/UsageService/UsageModels.swift`：`UsageSnapshot`(tier/shortWindow/longWindow)、`Window`(usedPercent/used/limit/resetsAt)、`UsageResult`(accountId/snapshot/fetchedAt/fresh/status)、`UsageResultStatus`(.ok/.noData/.authFailed/.networkUnavailable/.accountNotFound)；字段与 `usage-service/data-model.md §3` 一致
  depends: T001

✓ 检查点：`swift build` 通过；类型与 data-model 对齐

---

## 阶段 2：数据层

- [x] T010 P0 实现 `UsageCache` `Sources/UsageService/UsageCache.swift`：路径 `~/Library/Application Support/ClaudeSwapMenu/usage_cache.json`(0600)；schema `{version,entries:{accountId:{snapshot,fetchedAt,sourceFresh}}}`；内存镜像 + `read/write/remove`；损坏/缺失→空缓存
   depends: T001
- [x] T011 P0 实现同账号并发去重 `InFlight` `Sources/UsageService/InFlight.swift`：accountId→进行中 Task；同账号复用或回旧缓存
   depends: T010

✓ 检查点：缓存读写持久化；去重表正确

---

## 阶段 3：功能实现（按 spec 用户故事）

### US-1 (P0)：查询用量快照（含缓存写）
**目标**：fetchUsage 成功→写缓存→返回 fresh 结果
**独立验证**：查询后 cache 更新且返回短/长窗口数据
**对应 AC**：AC-01、AC-02

- [x] T020 P0 实现 `UsageApiClient` `Sources/UsageService/UsageApiClient.swift`：URLSession `GET api.anthropic.com/api/oauth/usage` Bearer=account.access_token；超时 连接10s/读15s；Codable 解析→UsageSnapshot（短/长窗口 usedPercent/resetsAt；usedPercent 缺失时 used/limit 本地算；窗口缺失容错）；不伪造请求头（仅 Bearer+标准 UA）
   depends: T002
- [x] T021 P0 实现 `UsageService.fetchUsage(accountId:) async -> UsageResult`（actor）：取 access_token 经本模块 T022 桥接 → UsageApiClient 查询 → 成功写 UsageCache + 返回 `fresh=true`；同账号去重经 InFlight
   depends: T020, T011, T022
- [x] T022 [P] P0 实现取凭据桥接 `UsageService.accessToken(for:)`→`account-credentials.accessToken(for:)`：needsReauth/nil 时返回 nil（触发 .accountNotFound/.authFailed）
   depends: T002, T010@account-credentials

✓ 检查点：有效账号查询返回短/长窗口；缓存更新且再次读取一致（AC-01/02）

### US-2 (P0)：失败降级（含新鲜度/无数据）
**目标**：实时失败有缓存→旧数据+fresh=false+旧时间戳；无缓存→无数据状态
**独立验证**：断网/失败时返回降级结果与新鲜度标识
**对应 AC**：AC-03、AC-04、AC-05、AC-06（离线）

- [x] T030 P0 实现降级分支：实时失败 + 有缓存→返回 `UsageCache` 旧快照 + `fresh=false` + 旧 fetchedAt；+ 无缓存→`snapshot=nil` + `fresh=false` + `.noData`；不捏造数值（EC-01）
   depends: T021, T010
- [x] T031 P1 实现失败原因分类（FR-05 SHOULD）：授权失效(401)→.authFailed；网络不可用→.networkUnavailable；账号不存在/nil token→.accountNotFound
   depends: T020
- [x] T032 P0 实现 `UsageService.cachedSnapshot(for:) -> (UsageSnapshot?, Int64?)`：不触发网络，直接读镜像（供 menu-ui 平时展示 + 降级时间戳）
   depends: T010

✓ 检查点：实时失败+有缓存回旧+时间戳；无缓存回无数据；离线回旧+时间戳；fresh 标识可区分（AC-03/04/05/06）

---

## 阶段 4：集成与收尾

- [x] T090 P1 与 app-scheduler 联调 `fetchUsage`（契约 usage-service/contracts.md §1）：tick/手动刷新触发
  depends: T021
- [x] T091 P1 与 menu-ui 联调 `cachedSnapshot`（契约 §1，数据共享）
  depends: T032
- [x] T099 P0 安全自查：access_token 不写 usage_cache、不入日志；不伪造请求头；usage_cache.json 0600
   depends: T020, T030

✓ 检查点（阶段4）：app-scheduler/menu-ui 调用接口契约通过；安全自查通过

---

## 任务统计
总数：13
P0: 10（T001,T002,T010,T011,T020,T021,T022,T030,T032,T099）
P1: 3（T031,T090,T091）
P2: 0
跨模块 @ 依赖：T010@account-credentials（accessToken 桥接，方向合法，见本文 T022 depends）
