---
title: "usage-service — 原生 App 高层设计"
module_type: native-app
version: "0.1"
status: Draft
date: "2026-08-20"
---

# usage-service 高层设计（HLD）

> 与其余 3 模块同处一个 SwiftPM 单二进制。本 HLD 聚焦 usage-service 职责层面（用量查询 / 本地缓存 / 失败降级）。共享的进程/构建顶层策略同 account-credentials HLD §2。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| App 名称 | Claude Swap Menu（模块：usage-service） |
| 目标平台 | macOS |
| 实现语言 / 框架 | Swift 6.2 + Foundation（URLSession + Codable） |
| 发布渠道 | 同 account-credentials（手工 .app + ad-hoc 签名） |
| 对外职责 | 按账号查用量快照（短/长窗口额度），写本地缓存，失败降级返回旧数据 |
| 主要后端依赖 | Claude usage 接口（`api.anthropic.com` OAuth usage 端点，Bearer 真实 access_token） |

---

## 2. 技术上下文（必填）

| 维度 | 决策 | 备注 |
|:--- | :--- | :--- |
| 语言 / SDK 版本 | Swift 6.2 | |
| 最低支持系统版本 | macOS 13+ | |
| 构建工具 | SwiftPM | |
| 本地持久化方案 | JSON 缓存 `usage_cache.json`（0600）按账号存最近一次成功快照 | |
| 云同步方案 | 无 | |
| 网络库 | URLSession + Codable | |

---

## 3. 状态管理架构（必填）

### 3.1 状态层级

```
[模块状态]    UsageService（内存缓存镜像 + 进行中请求记账）
    │
[瞬态]       单次 fetchUsage 的异步任务状态
```

### 3.2 状态容器职责

| 层级 | 容器类型 | 职责 | 生命周期 |
|:--- | :--- | :--- | :--- |
| 模块 | `UsageService` | 查询调度入口、缓存读写、降级决策、新鲜度标识 | App 生命周期 |
| 瞬态 | 单次请求 Task | 一次 fetchUsage 的异步执行 | 单次查询 |

### 3.3 单向数据流

```
调用方(菜单/调度) → UsageService.fetchUsage(account)
   →(分支) 实时查询成功 → 写缓存 → 返回({实时, 时间戳, fresh=true})
              实时失败 + 有缓存 → 返回({旧数据, 旧时间戳, fresh=false, 降级})
              实时失败 + 无缓存 → 返回({无数据, fresh=false, 无数据状态})
```

---

## 4. 导航架构（必填）

> 本模块无专属视图；用量数据由 menu-ui 在账号行展示。本模块只产出数据 + 新鲜度标识。

### 4.1 导航方案选型

| 字段 | 内容 |
|:--- | :--- |
| 主导航结构 | 无（数据提供方） |
| 呈现 | menu-ui 账号行消费 `UsageSnapshot`（短/长窗口 + 时间戳 + fresh 标识） |

---

## 5. 内存管理规则（必填）

| 场景 | 规则 |
|:--- | :--- |
| URLSession dataTask | 用完即释放，闭包 `[weak self]` |
| 缓存镜像 | 仅保最近快照（每账号一条），不累积历史 |
| 进行中请求记账 | 用字典记 accountId → Task，去重避免并发重复请求同账号 |

**内存泄漏检测：** 代码纪律（weak capture）+ 长跑观察。

---

## 6. 并发模型（必填）

### 6.1 线程规则

| 操作类型 | 执行线程 | 规则 |
|:--- | :--- | :--- |
| 缓存镜像读写 | 主线程（`@MainActor`） | 状态写入主线程 |
| 网络请求 | 后台线程 | URLSession 默认后台回调；结果回主线程更新缓存 |
| 缓存文件 IO | 后台线程 | 避免阻塞主线程 |

### 6.2 并发安全规则

- 同账号请求去重（同账号进行中则复用 / 返回旧缓存）。
- 缓存写串行化（主线程）。
- 不同账号查询可并发，但调度层（app-scheduler）会限流以低频策略规避风控——本模块不做频次决策。

---

## 7. 网络层架构（必填）

### 7.1 网络层选型

| 字段 | 内容 |
|:--- | :--- |
| 网络库 | URLSession |
| 序列化 | Codable（JSON） |
| 认证方式 | Bearer Token（真实 access_token，来自 account-credentials） |
| usage 端点 | `api.anthropic.com` OAuth usage 端点（GET，Bearer）（参考 clauth usage 查询） |
| 超时配置 | 连接 10s / 读取 15s |

### 7.2 请求 / 响应处理

| 环节 | 用途 |
|:--- | :--- |
| Bearer 注入 | 从 account-credentials 取该账号 access_token，附 Authorization |
| 新鲜度标识 | 返回结果附 `fresh: Bool` + 数据时间戳 |
| 错误分类 | 授权失效 / 网络不可用 / 账号不存在（FR-05 SHOULD）→ 上层针对性提示 |
| 不伪造请求头 | **明确只用 Bearer + 标准 UA，不伪装 axios/x-stainless**（安全边界） |

### 7.3 离线与缓存策略

| 策略 | 说明 |
|:--- | :--- |
| 离线读 | 优先返回本地缓存 + 旧时间戳 + fresh=false（EC-02 / NFR-04） |
| 实时失败降级 | 同上，旧缓存作降级来源 |
| 缓存写失败 | 实时结果仍返回调用方，标记缓存未更新（EC-04） |

> 响应字段精确结构（短/长窗口额度口径、窗口到期时间）由后续 `/xf-detail` 的 data-model 定义，不影响本层架构方向（URLSession GET + Codable 解析 + 缓存 + 降级）。

---

## 8. 本地持久化策略（必填）

| 数据类型 | 存储方案 | 说明 |
|:--- | :--- | :--- |
| 用量缓存 | `~/Library/Application Support/ClaudeSwapMenu/usage_cache.json`，0600 | 按账号存最近一次成功快照 + 时间戳 |
| 敏感数据 | 仅用量额度（非凭据），0600 保护；access_token 不在本模块持久化（由 account-credentials 管） |
| 用户偏好 | UserDefaults（suiteName `com.cgy.claudeswapmenu`） | 刷新开关等（与 app-scheduler 共享） |

---

## 9. 云同步与离线策略（适用时填）

不适用（无云同步）。

---

## 10. 扩展点与权限声明（必填）

| 权限 / 扩展 | 用途 | 申请时机 |
|:--- | :--- | :--- |
| 网络出站 | usage 查询 | 调度/手动刷新触发时 |

---

## 11. 安全设计（必填）

| 威胁 | 防御措施 |
|:--- | :--- |
| 凭据泄露 | access_token 不在日志、不写缓存文件；仅内存持有用于请求 |
| 伪造客户端 | 不做：不伪装请求头（与研究结论一致，usage 端点不需伪造） |
| 高频风控 | 本模块不做频次决策，交 app-scheduler 低频限流 |
| 缓存泄露 | usage_cache.json 0600 |

---

## 12. 观测与运维（必填）

### 质量目标

| 指标 | 目标值 | 说明 |
|:--- | :---: | :--- |
| 缓存读取延迟 | ≤ 200 ms | spec NFR-01 |
| 实时查询不阻塞 UI | 是 | 后台线程 |
| 崩溃率 | ≥ 99% sessions | |

### 崩溃与错误收集

| 维度 | 方案 |
|:--- | :--- |
| 崩溃收集 | 本地日志 |
| 性能 | 开发期观察 |

### 日志与追踪

| 维度 | 方案 |
|:--- | :--- |
| 设备日志 | `os_log`，Debug 详细/Release Error+；**不含 token** |
| 查询日志 | 记录账号 → 成功/失败原因 + 耗时；不记录响应里的额度数值以外的敏感项 |

### 健康检查

| 检查项 | 判定条件 | 失败行为 |
|:--- | :--- | :--- |
| 缓存可读写 | 启动可加载 usage_cache.json | 容错：缺失则视为无缓存，不崩 |

---

## 13. 失败模式与降级（必填）

| 失败场景 | 影响 | 降级策略 | 恢复方式 |
|:--- | :--- | :--- | :--- |
| 实时失败 + 有缓存 | 数据非实时 | 返回旧缓存 + 时间戳 + fresh=false（EC-02） | 下次成功刷新 |
| 实时失败 + 无缓存 | 无数据 | 返回「无数据」状态不捏造（EC-01） | 首次成功查询后建立缓存 |
| 账号不存在/授权失效 | 查询无意义 | 返回「账号不可用」不发起（EC-03） | 重新导入/修复账号 |
| 缓存写失败 | 下次无降级来源 | 实时结果仍返回，标记缓存未更（EC-04） | 后续成功写缓存修复 |

---

## 附：架构方向探索（步骤 2.2 记录）

单体单进程 AppKit app 内的数据服务模块。同步 GET 查询 + 本地 JSON 缓存 + 失败降级，标准模式，无对等分叉、无技术不确定项（URLSession/Codable/JSON 缓存均为成熟模式；响应字段细节归 detail 的 data-model）。
