# Claude Swap Menu 核心功能全集（首个变更）跨模块协调视图

> 本文件是跨模块集成的导航与协调中心，不是任务汇总表。
> 各模块内部任务在对应 `task.md` 中管理，通过下方索引导航。

## 基本信息

| 属性 | 内容 |
| :--- | :--- |
| **变更编号** | CHG-20260820-001 |
| **变更名称** | Claude Swap Menu 核心功能全集（首个变更） |
| **生成时间** | 2026-08-20 |

---

## 1. 模块任务索引

| 模块 | 类型 | 任务文件 | 任务数 |
| :--- | :--- | :--- | :--- |
| account-credentials | native-app | [`task.md`](./account-credentials/task.md) | 19 |
| usage-service | native-app | [`task.md`](./usage-service/task.md) | 13 |
| app-scheduler | native-app | [`task.md`](./app-scheduler/task.md) | 15 |
| menu-ui | native-app | [`task.md`](./menu-ui/task.md) | 15 |

> 模块依赖方向（源自 `xspec/xf/PRODUCT.md` 模块依赖关系表）：account-credentials 为最底层；usage-service → account-credentials；app-scheduler → {usage-service, account-credentials}；menu-ui → {usage-service, account-credentials, app-scheduler}。本视图所有跨模块边均不超出此声明。

---

## 2. 跨模块执行顺序

<!--
  基于模块间依赖关系生成，展示推荐的启动和实现顺序。
  更细粒度的任务依赖可通过 xf-deps.mjs 脚本查询：
  node .xflow/scripts/xf-deps.mjs --module <name>
-->

```mermaid
flowchart LR
    ACC["account-credentials<br/>最底层：Keychain/Vault/OAuth/切换"]
    USG["usage-service<br/>依赖 acc（取 access_token）"]
    SCH["app-scheduler<br/>依赖 acc+usage（刷新/状态）"]
    UI["menu-ui<br/>依赖 acc+usage+scheduler（展示/转发/.app 组装）"]
    ACC --> USG
    ACC --> SCH
    USG --> SCH
    ACC --> UI
    USG --> UI
    SCH --> UI
```

实现策略：4 模块的阶段 1（环境与基础）可并行启动；跨模块任务在 `depends: TNNN@module` 处阻塞，待上游对应任务完成后再实现。account-credentials 是关键路径瓶颈（被三模块依赖），其 T010（AccountVault）/T011（KeychainStore）/T022（ProfileProbe）应优先推进以解锁下游桥接任务。

---

## 3. 跨模块集成任务

<!--
  仅收录跨越模块边界的集成任务，不包含任何模块内部任务。
  典型场景：前后端联调、API 契约验证、E2E 测试、多模块数据流对齐。
  任务编号从 I001 起，与模块内 T 编号区分。
  依赖标注继续使用 depends: TNNN@module 格式指向具体模块任务。
-->

### 阶段：契约联调门禁

- [x] I001 P0 凭据链契约联调：account-credentials 对外暴露的 `accessToken(for:)`（由 AccountVault 提供，见 acc T010）、`listAccounts()/currentId`（acc T010）、`accountsStatus`（acc T050）、`importCurrentSession/applySwitch/remove`（acc T024/T030/T040，`importAccount` 已删除见 acc task.md US-1）被 usage-service（T022 桥接）、app-scheduler（T021 桥接）、menu-ui（T030/T031/T040/T041 转发）调用时，逐契约验证签名/返回/错误分支与 `account-credentials/contracts.md §1` 一致（涉及模块：account-credentials ↔ usage-service / app-scheduler / menu-ui）
  depends: T010@account-credentials, T050@account-credentials, T023@account-credentials, T024@account-credentials, T030@account-credentials, T040@account-credentials, T022@usage-service, T021@app-scheduler, T030@menu-ui, T031@menu-ui, T040@menu-ui, T041@menu-ui

- [x] I002 P0 用量链契约联调：usage-service 对外暴露的 `fetchUsage(accountId:)`（usage T021）、`cachedSnapshot(for:)`（usage T032）被 app-scheduler（T022 桥接触发刷新）、menu-ui（T030 展示读取）调用时，验证与 `usage-service/contracts.md §1` 一致；含降级返回（fresh=false/old fetchedAt/noData）口径对齐（涉及模块：usage-service ↔ app-scheduler / menu-ui）
  depends: T021@usage-service, T032@usage-service, T022@app-scheduler, T030@menu-ui

- [x] I003 P0 调度链契约联调：app-scheduler 对外暴露的 `refreshNow() async`（scheduler T041）、`activeState: AsyncStream<ActiveState>`（scheduler T040）、`usageState(for:)`（scheduler T040）、`autoRefreshEnabled/refreshIntervalSec`（scheduler T003/T023）被 menu-ui（T020 图标订阅、T041 手动刷新入口）调用时，验证与 `app-scheduler/contracts.md §1` 一致；含退避期手动刷新忽略 shouldRefresh 语义（EC-04）（涉及模块：app-scheduler ↔ menu-ui）
  depends: T040@app-scheduler, T041@app-scheduler, T023@app-scheduler, T020@menu-ui, T041@menu-ui

### 阶段：端到端验证

- [x] I004 P0 端到端用户流验证：安装 `.app` + LaunchAgent（menu-ui T004/T005/T090）→ 在 Claude Code 里登录账号 A、快捷导入当前 CC 会话（acc T024）→ 登录账号 B、再次导入当前会话（acc T024）→ 查看各账号 5h/7d 用量（usage T021 + menu-ui T030）→ 一键切换（acc T030 + menu-ui T031）→ 新开 CC 会话以新账号工作验证 → 断网/失败降级显示旧数据或无数据（usage T030 + menu-ui T032）；覆盖 AC-01~AC-07 与各 EC-01~04（导入新账号唯一路径改为「先登录再导入当前会话」，OAuth 带外导入已删除）
  depends: T024@account-credentials, T030@account-credentials, T021@usage-service, T030@usage-service, T040@app-scheduler, T041@app-scheduler, T030@menu-ui, T031@menu-ui, T032@menu-ui, T040@menu-ui, T090@menu-ui, T091@menu-ui

- [x] I005 P0 跨模块安全自查汇总：汇总四模块 T099 安全自查结论并交叉确认——token 经 `security -i` stdin 不入 argv、不写日志（acc）；access_token 不写 usage_cache、不入日志（usage）；默认低频 + 退避规避风控、MVP 不触发切换 autoSwitchEnabled=false（scheduler）；菜单不显 token/refresh_token、切换前可显确认、.app 路径校验拒绝 `../`、UserDefaults 不写凭据（menu-ui）；read-modify-write 保留 mcpOAuth sibling；accounts.json/usage_cache.json 0600；全链路无伪造客户端指纹/请求头
  depends: T099@account-credentials, T099@usage-service, T099@app-scheduler, T099@menu-ui

---

## 4. 质量门禁

- [x] 所有模块 task.md 任务已完成（4 模块共 62 个 T 任务：acc 19 + usage 13 + scheduler 15 + menu-ui 15）
- [x] 跨模块接口联调通过（I001 凭据链 / I002 用量链 / I003 调度链）
- [x] 验收标准全部覆盖（AC-01~AC-07，追溯见各模块 task.md 阶段 3 用户故事"对应 AC"标注）
- [x] E2E / 集成测试通过（I004 端到端用户流）
- [x] 代码审查完成
- [x] 部署前检查完成（.app 组装 + ad-hoc codesign + LaunchAgent 安装，见 menu-ui T004/T005；I005 安全自查汇总通过）
