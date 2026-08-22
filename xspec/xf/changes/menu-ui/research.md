---
Identifier: RESEARCH-001
module_type: native-app
Title: "menu-ui — 技术研究索引"
Author: "xf-research"
Status: Done
Version: "0.1"
Date: "2026-08-20"
---

# 研究索引：menu-ui

> 本变更（menu-ui）的技术不确定项研究产物索引。深浅分治：本文件为索引表，详细分析与片段见 `research/` 子目录。

---

## 研究课题表

| 编号 | 课题 | 深浅 | 子文件 | 结论摘要 | 推荐 |
|:---|:---|:---|:---|:---|:---|
| R-001 | 无 .app bundle 的 SwiftPM 裸二进制能否稳定常驻 macOS 菜单栏 + 自启动 | 深 | `research/menubar-persistence-without-app-bundle.md` | **能常驻但结构脆弱**：本机实跑证实裸二进制经 `setActivationPolicy(.accessory)` + `NSStatusItem` + `app.run()` 可被 LaunchServices 登记为 `type="UIElement"` 并稳定存活，无需 Info.plist/LSUIElement；但 `bundleID=[NULL]` 导致自启登录项、relaunch、App Nap 判据、defaults 域、未来公证等均缺失或脆弱，不宜作交付形态。 | **正式形态用"手工最小 .app bundle（LSUIElement=true）+ ad-hoc codesign + LaunchAgent 自启保活"**，全程不需 Xcode；裸二进制仅用于开发自测。 |

---

## 推荐结论（供 HLD 调整参考）

1. **菜单栏常驻**：技术可行。运行时 `setActivationPolicy(.accessory)` 与 Info.plist `LSUIElement=true` 双保险（后者需 .app bundle）。
2. **交付形态**：**不要**直接发裸二进制。手工组装最小 `.app`（`Contents/MacOS/<binary>` + `Contents/Info.plist{CFBundleIdentifier, CFBundleExecutable, LSUIElement=true, NSAppSleepDisabled=true}`），`codesign -s - --force` ad-hoc 签名——CommandLineTools 自带 codesign，无需 Xcode。
3. **自启动**：用 **LaunchAgent**（`~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist`，`RunAtLoad=true` + `KeepAlive={SuccessfulExit:false}`），`Program` 指向 .app 内可执行文件绝对路径。该路径对裸二进制与 .app 都成立，且在 macOS Sonoma+ 会出现在「系统设置 → 登录项 → 允许在后台」供用户开关。`AppDelegate` 须注册 `SIGTERM` dispatch source 调 `app.terminate(nil)` 以满足 launchd 强制约束。
4. **不要采用** `SMAppService`（依赖 .app bundle 且 notarytool 需 Xcode）。
5. **构建链不变**：仍是 `swift build`（SwiftPM），仅在 build 后加一个"组装 .app + ad-hoc 签名"的 shell 后处理步骤。
6. **UserDefaults**：用 `suiteName="com.cgy.claudeswapmenu"` 显式 suite，避免依赖可执行文件名域。

详见 `research/menubar-persistence-without-app-bundle.md`（含实证证据、Info.plist/LaunchAgent plist 片段、组装脚本、风险登记、验证清单）。
