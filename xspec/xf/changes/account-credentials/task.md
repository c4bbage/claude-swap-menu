---
title: "account-credentials 原生 App 任务清单"
module_type: native-app
status: implemented
date: "2026-08-20"
---

# account-credentials 原生 App 任务清单

## 文档信息

| 属性 | 内容 |
| :--- | :--- |
| **所属变更** | CHG-20260820-001 |
| **模块名称** | account-credentials |
| **模块类型** | native-app |
| **创建时间** | 2026-08-20 |

---

## 任务格式

```
- [ ] T{NNN} [P?] {优先级} 任务描述（含具体文件路径）
  depends: T{NNN}, T{NNN}@{other-module}
```

> P0=必须(MVP)；P1=重要；P2=可选。
> 跨模块依赖方向遵循 PRODUCT.md：本模块为最底层，无 @其他模块 依赖；被 usage-service/app-scheduler/menu-ui 依赖。

---

## 阶段 1：环境与基础

- [x] T001 [P] P0 建模块源文件目录 `Sources/AccountCredentials/`，删去默认模板 `Sources/claude-swap-menu/claude_swap_menu.swift`（若仍残留），调整 `Package.swift` 为单 executable target（产出物 `claude-swap-menu`）
- [x] T002 [P] P0 定义跨模块共享数据类型 `Sources/AccountCredentials/Models.swift`：`Account`/`OAuth`/`Profile`/`AccountStatus`/`ImportError`/`SwitchError`（字段与 `data-model.md §2` 一致；accountId=主键，email=显示键）
  depends: T001
- [x] T003 P0 实现账号库路径与 0600 权限工具 `Sources/AccountCredentials/VaultIO.swift`：`~/Library/Application Support/ClaudeSwapMenu/accounts.json`，目录 0700、文件 0600；损坏/缺失→重建空库 `{version:1,currentId:null,accounts:[]}`
  depends: T001

✓ 检查点：`swift build` 通过；类型与 data-model 对齐；空库可在缺失时自建

---

## 阶段 2：数据层

- [x] T010 P0 实现 `AccountVault`（actor）`Sources/AccountCredentials/AccountVault.swift`：内存镜像 + `load/save/list/upsert(by accountId)/remove/setCurrent`；去重按 accountId；持久化经 VaultIO
  depends: T002, T003
- [x] T011 P0 实现 `KeychainStore` `Sources/AccountCredentials/KeychainStore.swift`：以 `Process` 调 `/usr/bin/security`（service=`Claude Code-credentials`，account=$USER）；`find -w` 读、`add -U` 写（经 `security -i` stdin，token 不入 argv）、`delete`；退出码 44=errSecItemNotFound 处理；**read-modify-write 保留 mcpOAuth sibling**
  depends: T002
- [x] T012 P0 实现 `KeychainAccessActor` 串行化（在 KeychainStore 内或独立），保证 read-modify-write 原子；防止切换/快捷导入并发竞态
  depends: T011

✓ 检查点：账号库 CRUD 通过；Keychain 读出 blob 且 read-modify-write 不丢 mcpOAuth（在备用 item 或本机 CC item 验证）

---

## 阶段 3：功能实现（按 spec 用户故事）

### US-1（已删除）：PKCE 带外导入

> `PKCE.swift` / `OAuthImporter.swift`（T020/T021/T023 旧实现）已删除。它需要与 `importCurrentSession()` 相同的一次浏览器登录才能拿到凭据，却贴近 PRODUCT.md「不模拟官方客户端」边界（复用官方 client_id + loopback 回调），且导入完成后 `_currentId` 与 Keychain 实际活跃账号可能不一致（导入 B 不会让 Keychain 里的活跃账号跟着变成 B）。导入新账号的唯一入口现在是「导入当前会话」（见下方 US-2 对应实现）。AC-01/02/03 改由 `importCurrentSession()` 覆盖。

- [x] T022 P0 实现 `ProfileProbe` `Sources/AccountCredentials/ProfileProbe.swift`：用 access_token `GET /api/oauth/profile`（Bearer）取 email/display_name/account_id/subscription_tier；四字段全 Optional，失败/缺失降级（account_id 缺失→临时 UUID+probePending，email 缺失→显示键降级 display_name→accountId 前8位，见 data-model §2 显示键规则）
  depends: T010

### US-2 (P0)：快捷导入当前 CC 会话（首账号）
**目标**：一键读现有 Keychain blob.claudeAiOauth 入库，不修改 Keychain
**独立验证**：快捷导入后账号库+1且与当前 CC 登录一致；对应 AC-01、AC-03
**对应 AC**：AC-01、AC-03

- [x] T024 P0 实现 `AccountCredentials.importCurrentSession() async -> Result<Account,ImportError>`：KeychainStore 读 blob→取 claudeAiOauth→ProfileProbe→vault.upsert+setCurrent；**不写回 Keychain**
  depends: T011, T022, T010

✓ 检查点：快捷导入后账号库+1为当前 CC 账号；Keychain item 未被修改（AC-01/03）

### US-3 (P0)：一键切换账号
**目标**：切换=替换 Keychain 生效凭据，无需 logout/login
**独立验证**：切换后 Keychain blob.claudeAiOauth=目标账号、mcpOAuth 保留、当前标记更新
**对应 AC**：AC-04、AC-05（离线）、AC-06（写失败不变）

- [x] T030 P0 实现 `Switcher.applySwitch(accountId:) async -> Result<Void,SwitchError>`：从 vault 取账号→KeychainStore read-modify-write（换 claudeAiOauth、丢旧账号级 sibling、保 mcpOAuth）→vault.setCurrent→通知；读失败降级「仅写 login+告警」、写失败保持原凭据不变（EC-02）
  depends: T012, T010
- [x] T031 P0 切换生效验证：新开 cc 会话以新账号工作（手动验证口径，落地为说明）
  depends: T030

✓ 检查点：切换后 CC 新会话用目标账号；离线可切换；写失败时当前账号与生效凭据不变（AC-04/05/06）

### US-4 (P0)：删除账号（受保护）
**目标**：删账号库账号；删当前账号被阻止
**独立验证**：删非当前成功；删当前被阻止并提示
**对应 AC**：AC-07

- [x] T040 P0 实现 `AccountCredentials.removeAccount(accountId:) throws`：若 accountId==currentId 则抛受保护错误（EC-03）；否则 vault.remove
  depends: T010

✓ 检查点：删当前账号被阻止并提示（AC-07）

### US-5 (P1)：失效账号识别
**目标**：标记 needsReauth/probePending 的账号在列表可显
**独立验证**：失效账号在 status 标记
**对应 AC**：间接支撑 menu-ui AC-06/AC-07（状态展示），本模块 AC 无直接对应（spec FR-06 SHOULD）

- [x] T050 P1 实现 `accountsStatus` 暴露与 needsReauth 设置：profile 探针 probePending/account_id 占位回填逻辑；授权失效（usage 探测 401 或 token 过期）置 needsReauth=true
  depends: T010, T022

✓ 检查点：失效账号标记可查询

---

## 阶段 4：集成与收尾

- [x] T090 P1 与 usage-service 联调 `accessToken(for:)`：返回 access_token，needsReauth/nil 时返回 nil（契约见 contracts.md §1.2）
  depends: T010
- [x] T091 P1 与 app-scheduler 联调 `currentId/listAccounts`（契约 §1.1）
  depends: T010
- [x] T092 P1 与 menu-ui 联调 `import/applySwitch/remove/list/accountsStatus`（契约 §1.3-1.6）
  depends: T023, T024, T030, T040, T050
- [x] T099 P0 安全自查：token 不入 `security` argv（经 stdin）、不写日志；accounts.json 0600；read-modify-write 保留 mcpOAuth；无伪造请求头
  depends: T011, T021, T023

✓ 检查点（阶段4）：三模块联调接口契约通过；安全自查通过

---

## 任务统计
总数：19
P0: 15（T001,T002,T003,T010,T011,T012,T020,T021,T022,T023,T024,T030,T031,T040,T099）
P1: 4（T050,T090,T091,T092）
P2: 0
跨模块 @ 依赖：无出边（本模块为最底层，被 usage-service/app-scheduler/menu-ui 依赖）

## 实现文件清单

| 文件 | 对应任务 |
| :--- | :--- |
| `Package.swift` | T001 |
| `main.swift` | T001 |
| `Models.swift` | T002 |
| `VaultIO.swift` | T003 |
| `AccountVault.swift` | T010 |
| `KeychainStore.swift` | T011 |
| `KeychainAccessActor.swift` | T012 |
| `ProfileProbe.swift` | T022 |
| `AccountCredentials.swift` | T023, T024, T030, T040, T050, T090-T092 |
| `Switcher.swift` | T030 |
| `Extensions.swift` | utility |

## 安全自查结果

| 检查项 | 结果 | 位置 |
| :--- | :--- | :--- |
| token 不入 `security` argv | ✅ 经 `security -i` stdin | KeychainStore.swift:kcQuote |
| token 不写日志 | ✅ 无 print(token) | grep 全模块验证 |
| accounts.json 0600 | ✅ 写入时 setAttributes | VaultIO.swift:writeVaultFile |
| read-modify-write 保留 mcpOAuth | ✅ 切换时保留 sibling | KeychainAccessActor.swift |
| 无伪造请求头 | ✅ 仅 Bearer | ProfileProbe.swift |
| PKCE 带外导入（loopback + 官方 client_id） | 已删除，见 US-1 说明 | — |
