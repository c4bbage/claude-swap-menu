---
title: "app-scheduler — 原生 App 高层设计"
module_type: native-app
version: "0.1"
status: Draft
date: "2026-08-20"
---

# app-scheduler 高层设计（HLD）

> 与其余 3 模块同处一个 SwiftPM 单二进制。本 HLD 聚焦 app-scheduler 职责层面（低频刷新调度 + 指数退避 + 状态判断）。共享进程/构建顶层策略同 account-credentials HLD §2。MVP 不含自动切换触发（PRODUCT V2）；本模块为「自动切换 gate」预留接口但不实现切换触发。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| App 名称 | Claude Swap Menu（模块：app-scheduler） |
| 目标平台 | macOS |
| 实现语言 / 框架 | Swift 6.2 + Foundation（async/await + Task / DispatchSourceTimer） |
| 发布渠道 | 同 account-credentials（.app + ad-hoc 签名） |
| 对外职责 | 周期性驱动各账号用量刷新（低频、可关）+ 查询失败指数退避 + 为界面产出账号用量状态结论（充足/紧张/无数据） |
| 主要后端依赖 | 无直接网络（触发 usage-service 查询；从 usage-service 取快照；从 account-credentials 取账号列表/当前账号） |

---

## 2. 技术上下文（必填）

| 维度 | 决策 | 备注 |
|:--- | :--- | :--- |
| 语言 / SDK 版本 | Swift 6.2（structured concurrency async/await） | |
| 最低支持系统版本 | macOS 13+ | |
| 构建工具 | SwiftPM | |
| 本地持久化方案 | UserDefaults（刷新开关/间隔/退避参数；suiteName `com.cgy.claudeswapmenu`） | |
| 定时机制 | `Task` + `Task.sleep` 周期循环（或 DispatchSourceTimer），主线程刷新 UI | 避免与 NSStatusItem 重建竞态 |
| 云同步 | 无 | |
| 网络库 | 无（触发 usage-service） | |

---

## 3. 状态管理架构（必填）

### 3.1 状态层级

```
[模块状态]    SchedulerEngine（自动刷新开关、当前间隔、各账号连续失败计数与退避状态）
    │
[瞬态]       单次刷新 tick 的并发任务集（每账号一个，经 usage-service）
```

### 3.2 状态容器职责

| 层级 | 容器类型 | 职责 | 生命周期 |
|:--- | :--- | :--- | :--- |
| 模块 | `SchedulerEngine` | 维护开关/间隔/退避表、tick 触发、状态归纳 | App 生命周期 |
| 瞬态 | 单次 tick Task | 对各有效账号调用 usage-service.fetchUsage | 单次 tick |

### 3.3 单向数据流

```
Timer tick → SchedulerEngine.refreshAll()
   → 并发对每账号调 usage-service.fetchUsage（usage-service 内部限流/降级）
   → 结果回写 AppCoordinator 用量镜像
   → 归纳各账号 UsageState → 当前账号 ActiveState → 通知 menu-ui 刷新
失败账号 → 递增连续失败计数 → 下次间隔放大（退避）+ 上限
成功账号 → 清零计数 → 恢复常规间隔
```

---

## 4. 导航架构（必填）

> 本模块无视图。提供：①「立即刷新」入口（由 menu-ui 触发）；②状态结论数据（供 menu-ui 图标/行展示）；③刷新开关/间隔设置（由 menu-ui 设置项读写 UserDefaults）。

### 4.1 导航方案选型

| 字段 | 内容 |
|:--- | :--- |
| 主导航结构 | 无（后台调度） |
| 交互入口 | menu-ui「立即刷新」→ `SchedulerEngine.refreshNow()`（EC-04：不受退避约束） |

---

## 5. 内存管理规则（必填）

| 场景 | 规则 |
|:--- | :--- |
| 刷新 tick Task | 用 `[weak self]`，避免 SchedulerEngine 被长任务意外延命 |
| 退避表 | 仅保每账号计数 + 下次时间，极小 |
| 取消 | App 退出 / 关闭自动刷新时取消进行中 tick Task |

**内存泄漏检测：** 代码纪律 + 长跑观察（常驻进程对 ScheduleTask 泄漏敏感）。

---

## 6. 并发模型（必填）

### 6.1 线程规则

| 操作类型 | 执行线程 | 规则 |
|:--- | :--- | :--- |
| Timer tick 触发 | 后台 Task | `Task` async，sleep 等待 |
| 调用 usage-service | 后台 | 经 usage-service（其内部后台请求） |
| 状态/镜像回写 UI | 主线程（`MainActor.run`） | 通知 menu-ui 刷新在主线程 |
| 状态归纳计算 | 后台或主线程 | 计算轻量（< 100ms），可在回写前算好 |

### 6.2 并发安全规则

- 退避表（计数/下次时间）由 SchedulerEngine 内部串行访问（actor 或主线程）。
- 手动刷新 `refreshNow` 与自动 tick 不并发触发同一账号（usage-service 内部去重）。
- 自动刷新关闭即取消 tick Task，不残留。

---

## 7. 网络层架构（必填）

> app-scheduler 无直接网络层；所有查询经 usage-service（由 usage-service 决定降级/缓存）。本模块只决定「何时查、失败后多久再查、查完怎么归纳」。

### 7.1 网络层选型

| 字段 | 内容 |
|:--- | :--- |
| 网络库 | 无（委托 usage-service） |

### 7.3 离线与缓存策略（适用时填）

| 策略 | 说明 |
|:--- | :--- |
| 离线 tick | 仍触发 fetchUsage，usage-service 返回旧缓存 + fresh=false；状态归纳按旧数据或「无数据」 |
| 退避 | 连续失败放大间隔直到上限；成功恢复常规（EC-02） |

---

## 8. 本地持久化策略（必填）

| 数据类型 | 存储方案 | 说明 |
|:--- | :--- | :--- |
| 刷新开关/间隔/退避上限 | UserDefaults（suiteName `com.cgy.claudeswapmenu`） | 默认间隔 10 min、可关；退避有上限（NFR-04 可配置） |
| 状态结论 | 不持久化（每次按用量快照实时归纳） | |
| 敏感数据 | 无 | |

---

## 9. 云同步与离线策略（适用时填）

不适用。

---

## 10. 扩展点与权限声明（必填）

| 权限 / 扩展 | 用途 | 申请时机 |
|:--- | :--- | :--- |
| 后台运行（与 menu-ui 共享进程） | 定时刷新 | 菜单栏常驻期间 |
| 自动切换 gate（V2 预留） | 触发 account-credentials 切换 | MVP 不实现；仅预留接口与配置位 |

---

## 11. 安全设计（必填）

| 威胁 | 防御措施 |
|:--- | :--- |
| 高频请求触发风控 | 默认低频（10 min）+ 退避放大 + 上限；用户可关；不批量并行刷新多账号的 token（只查 usage） |
| 自动切换误触发 | MVP 不实现切换触发；V2 预留 gate 需用户显式开启阈值 |

---

## 12. 观测与运维（必填）

### 质量目标

| 指标 | 目标值 | 说明 |
|:--- | :---: | :--- |
| 状态归纳延迟 | ≤ 100 ms | spec NFR-01 |
| 单账号失败不影响其他账号 | 是 | spec NFR-02 |
| 退避不产生密集请求 | 是 | 退避放大 + 上限 |

### 崩溃与错误收集

| 维度 | 方案 |
|:--- | :--- |
| 崩溃收集 | 本地日志 |
| 性能 | 开发期观察 |

### 日志与追踪

| 维度 | 方案 |
|:--- | :--- |
| 设备日志 | `os_log`，记录 tick 触发/各账号成功失败/退避变化；不含凭据 |
| 调度日志 | 账号级结果（成功/失败/降级），不记录 usage 数值以外敏感项 |

### 健康检查

| 检查项 | 判定条件 | 失败行为 |
|:--- | :--- | :--- |
| 自动刷新开关可读写 | UserDefaults 正常 | 异常时默认走保守（开启低频） |

---

## 13. 失败模式与降级（必填）

| 失败场景 | 影响 | 降级策略 | 恢复方式 |
|:--- | :--- | :--- | :--- |
| 自动刷新关闭 | 不定时刷新 | 仅手动刷新可用（EC-01） | 用户开启 |
| 连续失败 | 数据陈旧 | 退避放大到上限，避免密集请求（EC-02） | 成功后恢复常规间隔 |
| 账号库为空 | 无对象可刷 | 空闲不报错（EC-03） | 导入账号后恢复 |
| 退避期手动刷新 | 需立即数据 | 不受退避约束立即执行（EC-04） | 手动触发即可 |
| 单账号持续失败 | 其他账号受影响 | 隔离：不影响其他账号刷新（NFR-02） | 该账号重导入/修复 |

---

## 附：架构方向探索（步骤 2.2 记录）

单体单进程 AppKit app 内的后台调度模块。低频 Timer + 指数退避 + 状态归纳，标准模式，无对等分叉、无技术不确定项。MVP 不含自动切换触发（PRODUCT V2），仅预留 gate 接口。状态判断口径（充足/紧张阈值比例）由 `/xf-detail` 在 data-model/参数化设计中确定，不影响本层架构方向。
