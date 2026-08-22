# Claude Swap Menu 产品定位

## 产品概述

一款 macOS 菜单栏原生小工具，面向使用多个 Claude Code 账号（ChatGPT OAuth 登录）的用户。它把分散在各个浏览器/账号里的额度查看与切换体验收敛到一个常驻菜单栏：用户可一眼看到所有账号的 5h / 7d 额度状况，一键在账号间切换，全程不离开当前工作流。

核心价值主张：**统一查看多账号用量 + 一键切换 + 尽量不触发 Anthropic 风控**。为此产品坚持「切换纯本地（改 Keychain）、查询低频被动 + 本地缓存 + 失败降级」的安全设计，明确不伪造客户端指纹、不模拟官方请求头、不做批量自动刷新 token。

配套实现为 Swift + AppKit（NSStatusItem）的轻量单二进制，内存占用小、启动快、后台静默，符合"轻量常驻小工具"的定位。

## 目标用户

| 用户角色 | 描述 | 核心诉求 |
| :--- | :--- | :--- |
| 多账号 Claude Code 重度用户 | 个人开发者/研究者，拥有 2-5 个 Pro 等 OAuth 账号，按额度余量轮换使用 | 一眼看全部账号额度、一键切换、避免逐个开浏览器 / 跑命令 |
| 在意账号安全的用户 | 担心高频自动化、模拟官方客户端导致 Anthropic 封号风控 | 切换零网络、查询低频 + 本地缓存、低封号风险 |
| 轻量工具偏好者 | 不愿常驻重型 GUI/Electron 应用 | 原生菜单栏、内存小、启动快、后台静默 |

## 模块结构

```mermaid
graph TD
    A["Claude Swap Menu"] --> UI["menu-ui（菜单栏 UI / 状态图标 / 下拉面板）"]
    UI --> SCH["app-scheduler（低频刷新 / 退避 / 状态判断）"]
    UI --> ACC["account-credentials（Keychain 凭据 / 备份 / 切换）"]
    UI --> USG["usage-service（usage 查询 / 本地缓存 / 降级）"]
    SCH --> USG
    SCH --> ACC
    USG --> ACC
```

### 模块列表

> 模块为逻辑职责边界（非独立项目/服务），全部实现在同一个 SwiftPM 单二进制（Swift + AppKit NSStatusItem）中。状态列的判定凭据为 `xspec/xf/modules/<name>/spec.md` 是否物理存在。

| 模块 | 类型 | 职责描述 | 状态 |
| :--- | :--- | :--- | :--- |
| account-credentials | native-app | Keychain 凭据读写、账号备份/导入导出、一键切换（替换 claudeAiOauth + 重启 Claude Code） | 规划中 |
| usage-service | native-app | usage 接口查询、本地缓存写入、失败降级返回旧数据 | 规划中 |
| menu-ui | native-app | 菜单栏状态图标（绿/黄/红/灰）+ 下拉面板展示各账号用量与操作入口 | 规划中 |
| app-scheduler | native-app | 低频刷新调度 + 指数退避 + 状态判断／自动切换 gate | 规划中 |

### 模块依赖关系

| 模块 | 依赖 | 依赖类型 | 说明 |
| :--- | :--- | :--- | :--- |
| usage-service | account-credentials | 接口调用 | 取 access_token 发起 usage 查询 |
| app-scheduler | usage-service | 接口调用 | 触发刷新、读取缓存结果 |
| app-scheduler | account-credentials | 接口调用 | 触发切换（自动切换 gate） |
| menu-ui | usage-service | 数据共享 | 读取 usage 缓存快照进行展示 |
| menu-ui | account-credentials | 接口调用 | 转发用户切换操作 |
| menu-ui | app-scheduler | 接口调用 | 触发/监听刷新与状态判断 |

## 产品边界

### 做什么
- macOS 菜单栏常驻状态图标与下拉面板，展示各账号用量条（套餐 / 5h 用量 / 7d 用量）
- 一键切换账号：替换 macOS Keychain 中 `Claude Code-credentials` 的 `claudeAiOauth`（纯本地、零网络请求）+ 重启 Claude Code
- 手动刷新 / 低频自动刷新（默认 10 分钟，可关闭）+ 本地缓存（`usage_cache.json`）+ 失败降级显示旧数据
- 账号导入 / 导出 / 备份（save 各账号完整 Keychain item，整体 read-modify-write 替换）
- 以当前活动账号的额度状态着色菜单栏图标（绿 / 黄 / 红 / 灰），提示是否需切换

### 不做什么
- 不伪造客户端指纹、不模拟官方 Claude Code 请求头（如 axios/x-stainless/UA 伪装）
- 不做批量自动刷新 token、不做 kick 类自动化请求
- 不解密、不分析、不改写官方协议
- 不支持 Claude API Key（ANTHROPIC_API_KEY）管理模式，只专注 ChatGPT OAuth 登录的 Claude 账号
- 不做云端同步 / 多设备共享（所有凭据仅本地存储，0600 权限）
- 不单独编辑 MCP server 额外登录项（`mcpOAuth` 等 sibling），切号时整体保留 / 替换，不做字段级修改

## 版本信息

| 属性 | 内容 |
| :--- | :--- |
| 版本 | 1.1.0 |
| 创建日期 | 2026-08-20 |
| 最后更新 | 2026-08-20 |
