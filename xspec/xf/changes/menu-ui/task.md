---
title: "menu-ui 原生 App 任务清单"
module_type: native-app
status: draft
date: "2026-08-20"
---

# menu-ui 原生 App 任务清单

## 文档信息

| 属性 | 内容 |
| :--- | :--- |
| **所属变更** | CHG-20260820-001 |
| **模块名称** | menu-ui |
| **模块类型** | native-app |
| **创建时间** | 2026-08-20 |
---

## 任务格式

```
- [x] T{NNN} [P?] {优先级} 任务描述（含具体文件路径）
  depends: T{NNN}, T{NNN}@{other-module}
```

> 跨模块依赖遵循 PRODUCT.md：menu-ui → usage-service（数据共享 cachedSnapshot）、menu-ui → account-credentials（接口调用，操作转发）、menu-ui → app-scheduler（接口调用，刷新触发/状态订阅）。`@` 引用均合法。本模块负责交付形态（.app 组装）与自启动（LaunchAgent 安装），归属 menu-ui（design 决策4/5）。

---

## 阶段 1：环境与基础

- [x] T001 P0 配置 `Package.swift` 为单 executable target `claude-swap-menu`（若未配）；建模块源文件目录 `Sources/MenuUI/`、`Sources/App/`（App 主入口）
- [x] T002 P0 实现 `AppDelegate` `Sources/App/AppDelegate.swift`：`NSApplication.shared`+`setActivationPolicy(.accessory)`+注册 SIGTERM dispatch source→`NSApp.terminate(nil)`（满足 launchd KeepAlive 语义）+初始化 AppCoordinator+`NSApp.run()`；entrypoint 用 `@main`（注意：main.swift 与 @main 不可共存，按 swift-tools 6.2 用 `@main struct` 或 `main.swift` 二选一）
  depends: T001
- [x] T003 [P] P0 定义图标配色资源 `Sources/MenuUI/StatusColors.swift`：绿/黄/红/灰 NSImage 或着色逻辑（充足/操作中/紧张/无数据）
  depends: T001
- [x] T004 [P] P0 实现最小 `.app` 组装脚本 `scripts/package.sh`：`swift build -c release` 后拼 `ClaudeSwapMenu.app/Contents/{MacOS/claude-swap-menu,Info.plist}`（CFBundleIdentifier=com.cgy.claudeswapmenu/CFBundleExecutable/LSUIElement=true/NSAppSleepDisabled=true，见 menu-ui/data-model.md §2）+ `codesign -s - --force --deep` ad-hoc
  depends: T001
- [x] T005 [P] P0 实现 LaunchAgent 安装/卸载脚本 `scripts/install-agent.sh`/`scripts/uninstall-agent.sh`：写/删 `~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist`（Label/ProgramArguments=绝对路径/RunAtLoad=true/KeepAlive={SuccessfulExit:false}，见 data-model §3）+ `launchctl load/unload`；不在 build 时自动写（决策5）
  depends: T004

✓ 检查点：`swift build` 通过；运行二进制菜单栏出现状态项；`scripts/package.sh` 产出可双击运行的 .app

---

## 阶段 2：数据层

- [x] T010 P0 实现 `AppCoordinator` `Sources/App/AppCoordinator.swift`：持有各模块引用 + 用量镜像/当前账号镜像 + 主线程刷新协调；接收上游结果回写 → 通知 MenuUI/StatusItem 重建
  depends: T002

✓ 检查点：AppCoordinator 能转发结果并主线程刷新

---

## 阶段 3：功能实现（按 spec 用户故事）

### US-1 (P0)：一眼判断当前账号状态（图标着色）
**目标**：菜单栏图标按当前账号 ActiveState 着色（绿/红/灰，操作中黄）
**独立验证**：状态变化时图标颜色随 ActiveState 改变，无需展开
**对应 AC**：AC-01

- [x] T020 P0 实现 `StatusItemController` `Sources/MenuUI/StatusItemController.swift`：创建 `NSStatusBar.system.statusItem`+button；订阅 app-scheduler `activeState: AsyncStream`（T040@app-scheduler）→ 按充足/紧张/noData 设色/标题；操作进行中短暂黄色
  depends: T010, T040@app-scheduler, T003

✓ 检查点：图标随当前账号状态变色（AC-01）

### US-2 (P0)：面板查看用量并切换
**目标**：展开面板列出账号库账号 + 用量 + 切换；失败提示且当前标记不变
**独立验证**：展开账号数=库；切非当前触发 account-credentials；失败提示标记不变
**对应 AC**：AC-02、AC-03、AC-05、AC-06、AC-07

- [x] T030 P0 实现 `MenuController` 构建 NSMenu `Sources/MenuUI/MenuController.swift`：当前账号摘要行（套餐+5h余量）+账号列表（账号名/当前标记/短长窗口用量条，读 usage-service.cachedSnapshot（T032@usage-service）+ account-credentials.listAccounts/accountsStatus（T010@account-credentials 提供 list/currentId，T050@account-credentials 提供 accountsStatus））+分隔+操作项；每次展开按需重建
  depends: T010, T032@usage-service, T010@account-credentials, T050@account-credentials
- [x] T031 P0 实现切换转发：点账号行「切换」→ `account-credentials.applySwitch`（T030@account-credentials... 见 acc task T030）；成功重建+当前标记移动；失败弹提示且标记不变（EC-03）
  depends: T030
- [x] T032 P0 实现无数据账号行「无数据」状态：cachedSnapshot 为 nil/fresh=false 且无旧→显示「无数据」非数值（EC-01）
  depends: T030

✓ 检查点：展开账号数=库；每行字段齐全；切换失败标记不变提示；无数据行不显数值（AC-02/03/05/06/07）

### US-3 (P1)：从面板导入新账号
**目标**：面板「导入当前 CC 会话」入口打开导入流程；完成/取消刷新列表无半成品
**独立验证**：导入入口可开流程；取消恢复面板无残留
**对应 AC**：AC-04、AC-07

> 「导入账号」（PKCE 带外导入）入口已随 `account-credentials.importAccount()` 一并删除（见 acc task.md US-1）。导入新账号唯一路径：先在 Claude Code 里登录目标账号，再点「导入当前 CC 会话」。

- [x] T040 P1 实现「导入当前 CC 会话」入口：转发 `account-credentials.importCurrentSession()`（acc task T024）；进行中态提示；完成刷新列表；取消恢复面板无半成品（EC-02）
  depends: T030, T024@account-credentials
- [x] T041 P1 实现「立即刷新」入口 → `app-scheduler.refreshNow()`（T041@app-scheduler）；结果回写重建
  depends: T030, T041@app-scheduler

✓ 检查点：导入入口可开流程；操作失败有提示（AC-04/07）

---

## 阶段 4：集成与收尾

- [x] T090 P0 端到端：安装 .app + LaunchAgent → 开机自启 + 崩溃重启验证（KeepAlive）；SIGTERM→terminate 语义
  depends: T004, T005, T002
- [x] T091 P0 集成测试：导入2账号→看各账号用量→一键切换→CC 新会话用新账号（验证口径）；失败/离线降级显示
  depends: T031, T040
- [x] T099 P0 安全自查：菜单不显 token/refresh_token；切换前可显确认；.app 路径校验拒绝 `../`；UserDefaults 不写凭据
  depends: T030, T031, T005

✓ 检查点（阶段4）：自启+崩溃重启通过；E2E 流程通过；安全自查通过

---

## 任务统计
总数：15
P0: 13（T001,T002,T003,T004,T005,T010,T020,T030,T031,T032,T090,T091,T099）
P1: 2（T040,T041）
P2: 0
跨模块 @ 依赖：T040@app-scheduler、T041@app-scheduler、T032@usage-service、T010@account-credentials、T050@account-credentials、T023@account-credentials、T024@account-credentials、T030@account-credentials（方向均合法，见 PRODUCT.md menu-ui→三上游）
