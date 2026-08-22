---
title: "menu-ui — 模块接口契约"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# menu-ui 接口契约（Contracts）

> **无对外接口契约**。menu-ui 是菜单栏展示层，不被其他模块调用（PRODUCT.md 中无任何模块依赖 menu-ui）。它只消费 account-credentials / usage-service / app-scheduler 的接口（详见各模块 contracts.md）。本文件显式声明"无对外契约"以完成 detail 阶段对齐。

---

## 1. 对外接口

无。本模块不向其他模块暴露进程内 API；只接收用户操作并转发给下游模块，结果经 AppCoordinator 回写。

## 2. 消费的下游接口（汇总，用于交叉对齐）

| 下游模块 | 调用 | 来源契约 | 用途 |
|:--- | :--- | :--- | :--- |
| account-credentials | `listAccounts/currentAccount/importCurrentSession/applySwitch/removeAccount/accountsStatus` | account-credentials/contracts.md §1 | 账号列表展示、导入、切换、删除、失效标记展示（`importAccount` 已删除） |
| usage-service | `cachedSnapshot(for:)` | usage-service/contracts.md §1 | 读缓存快照展示（不触发请求） |
| app-scheduler | `refreshNow()/activeState/usageState(for:)/autoRefreshEnabled/refreshIntervalSec` | app-scheduler/contracts.md §1 | 手动刷新触发、图标着色、设置开关 |

## 3. 依赖方向校验（对齐 PRODUCT.md）

| menu-ui → 依赖 | 类型 | PRODUCT 声明一致？ |
|:--- | :--- | :---: |
| → usage-service | 数据共享（cachedSnapshot） | ✓ |
| → account-credentials | 接口调用 | ✓ |
| → app-scheduler | 接口调用 | ✓ |

> 无人依赖 menu-ui（PRODUCT 无相关行）。无反向依赖、无循环。
