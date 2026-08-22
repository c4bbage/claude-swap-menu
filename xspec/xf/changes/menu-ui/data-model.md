---
title: "menu-ui — 原生 App 本地数据模型"
module_type: native-app
version: "0.1"
status: draft
date: "2026-08-20"
---

# menu-ui 本地数据模型（Data Model）

> 定义 menu-ui 持久化的非结构化数据：`.app` bundle 的 Info.plist 结构、LaunchAgent plist 结构、UserDefaults 键。用量/账号库 schema 不在本模块（见各自 data-model）。menu-ui 不持久化业务数据。

---

## 1. 概览（必填）

| 字段 | 内容 |
|:--- | :--- |
| 所属 App | Claude Swap Menu |
| 模块 | menu-ui |
| 持久化载体 | Info.plist（.app 内，构建期生成）、LaunchAgent plist（~/Library/LaunchAgents/）、UserDefaults(suiteName) |
| 敏感等级 | 低（无凭据） |

---

## 2. .app bundle Info.plist 结构

**位置**：`ClaudeSwapMenu.app/Contents/Info.plist`（构建期由 package.sh 写入）

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.cgy.claudeswapmenu</string>
  <key>CFBundleExecutable</key><string>claude-swap-menu</string>
  <key>CFBundleName</key><string>Claude Swap Menu</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>NSAppSleepDisabled</key><true/>
</dict>
</plist>
```

| 键 | 值 | 必填 | 说明 |
|:--- | :--- | :---: | :--- |
| CFBundleIdentifier | `com.cgy.claudeswapmenu` | 是 | bundle id；UserDefaults suiteName 与之对齐（研究建议解耦→显式 suiteName 见 §4） |
| CFBundleExecutable | `claude-swap-menu` | 是 | 可执行文件名（swift build 产物） |
| LSUIElement | true | 是 | 启动即 accessory（无 Dock 图标），与 `setActivationPolicy(.accessory)` 双保险。研究 R-001 |
| NSAppSleepDisabled | true | 是 | 防 App Nap 致定时刷新停滞。研究 R-001 |

> ad-hoc 签名：`codesign -s - --force --deep ClaudeSwapMenu.app`。不嵌入 entitlements（本地工具）。

---

## 3. LaunchAgent plist 结构

**位置**：`~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist`（由 install-agent.sh 写入；用户可删/系统设置可关）

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.cgy.claudeswapmenu</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Applications/ClaudeSwapMenu.app/Contents/MacOS/claude-swap-menu</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict><key>SuccessfulExit</key><false/></dict>
</dict>
</plist>
```

| 键 | 值 | 说明 |
|:--- | :--- | :--- |
| Label | `com.cgy.claudeswapmenu` | 与 bundle id 一致 |
| ProgramArguments | .app/Contents/MacOS/可执行 绝对路径 | 决策：安装脚本提示用户安装位置（默认 /Applications 或 ~/Applications） |
| RunAtLoad | true | 开机/加载即启动。研究 R-001 |
| KeepAlive.SuccessfulExit=false | 非正常退出(Signal/崩溃)即重启；正常 `NSApp.terminate` 视为 SuccessfulExit 不重启 | 配合 AppDelegate SIGTERM→terminate 语义。研究 R-001 |

> 安装脚本职责：拷贝 .app 到目标位置 → 写 plist（ProgramArguments 用真实绝对路径）→ `launchctl load`。卸载：`launchctl unload` + 删 plist（可选删 .app）。

---

## 4. UserDefaults 键（suiteName: `com.cgy.claudeswapmenu`）

> suiteName 显式指定（与可执行文件名解耦，研究建议）。menu-ui 与 app-scheduler 共享这些键。

| 键 | 类型 | 默认 | 说明 |
|:--- | :--- | :---: | :--- |
| `autoRefreshEnabled` | Bool | true | 自动刷新开关（app-scheduler 消费） |
| `refreshIntervalSec` | Int | 600 | 默认 10 分钟（决策，可配） |
| `launchAtLogin` | Bool | false | 是否安装 LaunchAgent（menu-ui 设置项控制 install-agent.sh） |
| `stateThreshold` | Double | 0.8 | 紧张阈值（app-scheduler 状态判断） |

> 不存：access_token/refresh_token/账号库/usage 缓存（均不在 UserDefaults）。

---

## 5. 迁移策略

| 载体 | 迁移点 | 说明 |
|:--- | :--- | :--- |
| Info.plist | 版本号变更 | 构建期重新生成，无运行时迁移 |
| LaunchAgent plist | Label/路径变更 | install-agent.sh 安装时覆盖更新；卸载旧 Label |
| UserDefaults | 键变更 | 显式 suiteName 便于清理；新增键带默认值，删除键忽略 |

---

## 6. 权限与安全

- .app 与 plist 不含凭据
- LaunchAgent ProgramArguments 用绝对路径，安装脚本校验路径在应用沙箱预期位置（拒绝 `../` 拼接）
- UserDefaults 不写敏感数据
