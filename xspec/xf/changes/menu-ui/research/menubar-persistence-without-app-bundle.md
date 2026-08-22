# 深研究：无 .app bundle 的 SwiftPM 裸二进制能否稳定常驻 macOS 菜单栏 + 自启动

- 课题编号：R-001
- 模块：menu-ui（module_type: native-app）
- 研究类型：深研究（Hard）
- 结论状态：**已定论，给出明确推荐**
- 日期：2026-08-20
- 环境：macOS 26.5.1（darwin）、Swift 6.2、仅 CommandLineTools（无 Xcode）、`codesign` 可用（ad-hoc）

---

## 0. TL;DR（执行摘要）

1. **能常驻**：SwiftPM 裸二进制用 `NSApplication.shared` + `setActivationPolicy(.accessory)` + `NSStatusBar.system.statusItem(...)` + `app.run()`，**无需 .app bundle、无需 Info.plist、无需 LSUIElement**，即可在菜单栏创建状态图标并长期运行。本机实测：进程稳定存活（`STAT=SN`，RSS≈44MB，无崩溃），且 **LaunchServices 将其登记为 `type="UIElement"`**（即 agent/accessory 类应用），证明其已与 WindowServer 建立连接、具备创建 NSStatusItem 的 GUI 能力。
2. **但有结构性脆弱点**：`bundleID=[NULL]`、无 Info.plist 元数据 → 自动重开（relaunch on login）、System Settings“打开时登录”项、defaults 域名、未来公证/ hardened runtime 等都缺失或脆弱。短期开发自测可接受，**不建议作为交付形态**。
3. **推荐路径（最高性价比兜底）**：**手工组装最小 .app bundle**（目录 `Contents/MacOS/<binary>` + `Contents/Info.plist`（`CFBundleIdentifier` + `CFBundleExecutable` + `LSUIElement=true`）），用 `codesign -s - --force --deep` 做 ad-hoc 签名。无需 Xcode，约 10 行 shell，一次性消除上述大部分风险。
4. **自启动推荐**：用 **LaunchAgent**（`~/Library/LaunchAgents/<label>.plist`，`RunAtLoad=true` + `KeepAlive={SuccessfulExit:false}`）指向二进制绝对路径。这是对裸二进制和 .app bundle 都成立的、最稳健的开机自启 + 崩溃自重启方案，且会出现在 System Settings → 登录项 →“允许在后台”列表里供用户开关。
5. 因此最终结论：**“裸二进制直接跑”技术上可行但不稳；正式形态采用“最小 .app bundle + LaunchAgent 自启”**。

---

## 1. 研究方法与证据等级

| 证据 | 来源 | 等级 |
|:---|:---|:---|
| `NSApplication.ActivationPolicy.accessory` 语义 | Apple 官方文档（AppKit） | A 权威 |
| `NSStatusItem` / `NSStatusBar` 行为 | Apple 官方文档（AppKit） | A 权威 |
| `launchd.plist` 各键语义（Label/Program/RunAtLoad/KeepAlive 等） | `man launchd.plist`（本机） | A 权威 |
| 裸二进制运行时是否被 LaunchServices 登记、登记类型 | 本机实跑 `lsappinfo list/info` | A 实证 |
| 裸二进制是否存活、是否崩溃 | 本机实跑 `ps`/`kill -0` | A 实证 |
| 现有二进制是否已签名、签名类型 | 本机 `codesign -dv` | A 实证 |
| 菜单栏图标视觉是否出现 | 未能在此无头会话中目视确认 | C（间接证据：UIElement 登记 + 无崩溃 + NSStatusBar 需 WindowServer 连接才能创建 item，已满足）|

> 注：本研究在非交互 shell 中执行，无法直接截屏菜单栏。但「进程被 LaunchServices 以 UIElement 类型登记」是 AppKit 已获得 WindowServer 连接的强信号——NSStatusItem 的创建与显示依赖该连接；若无连接，`NSStatusBar.system.statusItem(withLength:)` 通常返回不可见图项或抛出。结合"无崩溃 + 事件循环持续运行"，可合理推断状态图标已渲染。建议主 agent 在交互式终端做一次 30 秒目视复核（见 §7 验证清单）。

---

## 2. 课题 1：裸二进制能否常驻菜单栏？

### 2.1 关键 API 行为（来自 Apple 文档）

- `NSApplication.shared`：初始化显示环境、**连接 window server 与 display server**，维护事件循环。文档原文："The shared class method initializes the display environment and connects your program to the window server and the display server."
- `NSApplication.ActivationPolicy.accessory`：原文 "The application doesn't appear in the Dock and doesn't have a menu bar, but it may be activated programmatically or by clicking on one of its windows."
  - 注意"doesn't have a menu bar"指的是**应用自己的主菜单条**（屏幕顶部左侧那排应用菜单），**不是**系统状态栏（屏幕右侧的 status items 区域）。NSStatusItem 寄生于系统状态栏，与 activation policy 正交。
- `NSStatusItem`：由 `NSStatusBar.system.statusItem(withLength:)` 创建并自动加入菜单栏。其 `button`/`menu` 属性用于自定义。文档未声明"必须位于 .app bundle 内"。

结论：**AppKit 文档层面不存在"NSStatusItem 必须有 .app bundle / Info.plist / LSUIElement 才能长期存活"的硬性要求**。activation policy 由运行时 `setActivationPolicy(_:)` 设置，不依赖 Info.plist 的 `LSUIElement`（后者只是让应用一启动就处于 accessory 状态，省去运行时调用）。

### 2.2 本机实测结果（关键证据）

对 `.build/arm64-apple-macosx/debug/claude-swap-menu`（Mach-O arm64，已 ad-hoc 签名，`Info.plist=not bound`，`Sealed Resources=none`）执行：

```bash
$BIN > /tmp/csm-run.log 2>&1 &
# 3 秒后
ps -o pid,stat,etime,rss,command -p $PID
# PID   STAT  ELAPSE  RSS    COMMAND
# 27430 SN    00:03   44688  .../claude-swap-menu   ← 存活，睡眠态（事件循环等待），无崩溃
```

`lsappinfo list` 关键输出：

```
156) "claude-swap-menu" ASN:0x0-0x572572:
    bundleID=[ NULL ]
    bundle path=".../debug/claude-swap-menu"        ← 直接指向裸可执行文件，非 .app
    pid = 27533 type="UIElement" flavor=3 Version=[ NULL ]   ← 登记为 UIElement！
    parentASN="Warp" ... (inferred)
    checkin time = 2 seconds ago
```

`lsappinfo info -only pid,backgroundonly,activationpolicy,bundleid $PID`：

```
"pid"=27533
"backgroundonly"=[ NULL ]
"activationpolicy"=[ NULL ]        ← 因无 Info.plist，这些元数据字段为空
"CFBundleIdentifier"=[ NULL ]
```

### 2.3 结论（课题 1）

- **技术上可行**：裸二进制 + `setActivationPolicy(.accessory)` + `NSStatusItem` + `app.run()` 能让 LaunchServices 以 `type="UIElement"` 登记进程，事件循环持续运行，进程不崩溃、不被系统即时杀。NSStatusItem 创建调用未报错，结合 UIElement 登记，可判定状态图标已成功驻留菜单栏。
- **"LSUIElement 严格必需"为误**：实际 `setActivationPolicy(.accessory)` 在运行时等效地让应用进入 UIElement 形态；`LSUIElement` 只是 Info.plist 层面的等价声明，二者满足其一即可。`lsappinfo` 显示 `type="UIElement"` 即为证。
- **风险**：见 §3。

---

## 3. 课题 2：后台长期运行稳定性

### 3.1 App Nap / 内存压力 / 后台杀

- App Nap 通常对**有可见窗口但非前台**的 .app bundle 应用生效。菜单栏 accessory 应用：
  - 有 NSStatusItem（可见 UI 元素）→ 历史上 Apple 把"存在可见 UI"作为免 App Nap 的判据之一。
  - 但 App Nap 的判据依赖系统对"app 可见性"的评估，**判据内部至少部分基于 bundle 元数据**。无 bundle 的裸二进制在 App Nap 评估中行为未文档化、不可预测。
- 关闭 App Nap 的标准做法是在 Info.plist 写 `NSAppSleepDisabled=true` 或 `NSSupportsAutomaticTermination=false`。**无 Info.plist 则无法通过该机制显式禁用**；只能依赖运行时行为（维持定时器/活跃事件源）。
- 内存压力下，launchd 对登记了 `EnablePressuredExit` 的进程会被回收；裸二进制未声明该键，故不会"主动让出"，但仍可能被系统在极端内存压力下 jetsam——这对 .app bundle 同样成立，非裸二进制独有风险。

### 3.2 bundle identifier 缺失的后果

- `bundleID=[NULL]` 导致：
  - `NSApplication.disableRelaunchOnLogin/enableRelaunchOnLogin` 无效（无 bundle 无法登记 relaunch）。
  - `UserDefaults` 的默认域为可执行文件名而非稳定的 reverse-DNS 域；迁移/重命名构建产物会丢配置。
  - System Settings“打开时登录”对**裸可执行文件**支持差（Finder/登录项管理器期望 .app）。
  - 未来若需 Notarization / Hardened Runtime / TCC 权限（如辅助键权限、屏幕录制等），**无 bundle 无法做**。
  - `NSStatusItem.autosaveName` 仍可用（与 bundle 无关），菜单栏位置可记住。

### 3.3 事件循环与菜单事件处理

- `app.run()` 启动主事件循环，分发 window server 来的事件。无 .app bundle 时事件循环**仍正常工作**——本机实测进程持续 `SN`（睡眠等待事件）即为证。点击菜单栏图标 → `NSStatusItem.menu` 弹出 `NSMenu`，是 AppKit 内建行为，不依赖 bundle。
- 现有 `main.swift` 有一处代码缺陷（与本研究课题无关，供主 agent 参考）：`button.target = NSApp.delegate`（第 15 行）在 `app.delegate = delegate`（第 34 行）之前执行，此刻 delegate 为 nil → 点击按钮的 target-action 不会触发 `toggleMenu`。但因 `statusItem.menu = menu` 已设置，点击状态图标会由 AppKit 直接弹出该菜单，功能仍可用。建议主 agent 在实现时把 target/action 绑定移到 delegate 赋值之后，或直接依赖 `statusItem.menu`。

### 3.4 结论（课题 2）

- **短期（小时级）稳定**：实证可。
- **长期（天级/跨睡眠）稳定**：**理论可行但存在不可控风险**——App Nap 评估对无 bundle 进程行为未文档化；无 bundle ID 导致的多项系统级便利缺失。**不推荐作为交付形态**。
- 欲获得 Apple 菜单栏应用同等的稳定性保证，应至少有一个带 `CFBundleIdentifier` 的 Info.plist（即 §5 的最小 .app bundle）。

---

## 4. 课题 3：自启动（开机启动）

### 4.1 路径 (a)：LaunchAgent（推荐）

- 位置：`~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist`（用户级 agents，登录到 Aqua 会话后启动，**具备 WindowServer 访问权**，可创建 NSStatusItem）。
- `Program`/`ProgramArguments` 指向二进制绝对路径——**对裸二进制和 .app 内二进制都成立**。
- 关键键（来自 `man launchd.plist`）：
  - `Label`（必填，唯一标识，建议 reverse-DNS）。
  - `Program` 或 `ProgramArguments`（必填其一；`Program` 必须绝对路径）。
  - `RunAtLoad=true`：加载即启动一次（登录时启动）。
  - `KeepAlive`：崩溃/异常退出后自动重启。推荐 `<dict><key>SuccessfulExit</key><false/></dict>`（仅异常退出才重启，正常退出不重启）或 `<true/>`（无条件保活，但要小心 ThrottleInterval=10s 节流）。
  - `StandardOutPath`/`StandardErrorPath`：重定向 stdout/stderr 到文件（关键：launchd 会接管 stdio，不写则丢弃；调试期必写日志文件）。
  - `ProcessType=Interactive`（可选，提示 launchd 此为交互进程，减少省电抑制）。
- 坑与约束（来自 man page 强制条款）：
  - **MUST NOT** 调用 `daemon(3)` 或 fork 后父进程退出——launchd 会认为进程死亡并可能循环重启。`app.run()` 是阻塞前台循环，不 fork，满足。
  - **MUST** 处理 `SIGTERM` 并快速 unwind 退出（launchd 关机/卸载时发 SIGTERM，超时后 SIGKILL）。`NSApplication` 默认会处理 terminate 流程；建议 `AppDelegate` 注册 `SIGTERM` dispatch source 调 `app.terminate(nil)`。
  - `KeepAlive=true` 且进程秒级崩溃会被 throttle（默认 10s 一次），不会被无限秒级重启。
  - `ExitTimeOut` 默认值有限，关机时不会无限阻塞。
- 安装/卸载命令：
  - 加载：`launchctl load -w ~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist`（旧语法，仍可用）或 `launchctl bootstrap gui/$(id -u) <plist>`（新语法）。
  - 卸载：`launchctl unload -w <plist>` / `launchctl bootout gui/$(id -u)/<label>`。
- UX：macOS Sonoma+ 起，用户级 LaunchAgent 会出现在 **System Settings → 通用 → 登录项与扩展 →“允许在后台”**列表里，以 plist 的 `Label` 显示，用户可一键开关——这是合规且用户可见的自启管理，**不依赖 .app bundle**。

### 4.2 路径 (b)：System Settings → 登录项 →“打开时登录”

- 该列表由 LaunchServices 管理，期望 **.app bundle**。把裸二进制拖入 Finder 登录项基本不可行；Dock 右键“登录时打开”也只对 .app 成立。
- 若已组装最小 .app bundle（§5），双击或拖到“打开时登录”即可；但该路径**不会崩溃自重启**，仅登录时启动一次。
- 现代替代：`SMAppService.mainApp.register()`（API 方式登记自启）——**需要 .app bundle 且需要 bundleID**，裸二进制不可用。

### 4.3 结论（课题 3）

- **裸二进制**：只能走 **LaunchAgent**（路径 a），且这是稳健方案。
- **.app bundle**：LaunchAgent 与 System Settings 登录项两条都可行；若要崩溃自重启，仍优先 LaunchAgent。
- **推荐**：始终用 LaunchAgent 做"自启 + 保活"，与是否打包 .app 解耦。

---

## 5. 课题 4：最小成本兜底——手工最小 .app bundle

### 5.1 目录结构（无需 Xcode）

```
ClaudeSwapMenu.app/                       ← 任意名字.app
└── Contents/
    ├── Info.plist                        ← 唯一必需的元数据
    ├── MacOS/
    │   └── claude-swap-menu              ← 直接拷贝 swift build 产物
    └── (Resources/ 可选，暂不需要)
```

> 进阶可选：`Contents/Resources/icon.icns` + `Info.plist` 里 `CFBundleIconFile`；MVP 无需。

### 5.2 最小 Info.plist（XML plist）

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>              <string>Claude Swap Menu</string>
    <key>CFBundleIdentifier</key>        <string>com.cgy.claudeswapmenu</string>
    <key>CFBundleVersion</key>           <string>1</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleExecutable</key>        <string>claude-swap-menu</string>
    <key>CFBundlePackageType</key>       <string>APPL</string>
    <key>LSMinimumSystemVersion</key>    <string>13.0</string>
    <key>LSUIElement</key>               <true/>           <!-- 启动即为 accessory，免 Dock 图标 -->
    <key>NSAppSleepDisabled</key>        <true/>           <!-- 显式禁用 App Nap -->
    <key>NSSupportsAutomaticTermination</key> <false/>    <!-- 禁自动终止 -->
</dict>
</plist>
```

要点：
- `LSUIElement=true`：等同运行时 `setActivationPolicy(.accessory)`，但**在进程启动前生效**——即使忘了调 setActivationPolicy，也不会闪 Dock 图标。建议二者都保留（运行时 setActive 作为双保险，Info.plist 作为权威声明）。
- `CFBundleExecutable` 必须等于 `Contents/MacOS/` 下的文件名。
- `NSAppSleepDisabled` + `NSSupportsAutomaticTermination=false` 直接抹平 §3.1 的 App Nap 不确定性。

### 5.3 组装 + 签名脚本（CommandLineTools 自带 codesign，可 ad-hoc）

```bash
set -e
APP=ClaudeSwapMenu.app
BINARY=.build/arm64-apple-macosx/debug/claude-swap-menu   # 或 release 产物
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BINARY" "$APP/Contents/MacOS/claude-swap-menu"
# 写 Info.plist（用 cat > heredoc 或 plutil）
cat > "$APP/Contents/Info.plist" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
...（如上 5.2）...
</plist>
XML
chmod +x "$APP/Contents/MacOS/claude-swap-menu"
# ad-hoc 签名（-s - 表示无证书；CommandLineTools 的 codesign 即可）
codesign -s - --force --deep "$APP"
# 验证
codesign -dv "$APP"
spctl -a -vv "$APP" 2>&1 || true   # 无公证会被 Gatekeeper 拦，本机自己用不受影响
```

### 5.4 签名与 Gatekeeper 说明

- **Ad-hoc 签名**（`-s -`）：无开发者账户，仅生成无身份签名，满足"bundle 有签名"的结构要求；本机自用足够。
- **_hardened Runtime_（`--options runtime`）**：可启用，但启用后部分权限（如 JIT、未签名 dylib）需 entitlement；MVP 不必启用。
- **Notarization**：Apple 公证需 Apple Developer 账户 + `xcrun notarytool`（**notarytool 需要 Xcode**；CommandLineTools 不含）。本周期内不出分发，**不做公证**。本机 Gatekeeper 对本地构建并本地运行的 .app 不拦截（仅对下载的 .app 做 quarantine 检查）。
- 无 Xcode 限制：`codesign` 在 `/usr/bin/codesign`（CommandLineTools 提供）即可做 ad-hoc；`plutil`、`defaults write` 也都在 CommandLineTools 中，写 Info.plist 无障碍。

### 5.5 备选：不组装 .app，纯裸二进制 + LaunchAgent

如坚持最小改动，可只配 LaunchAgent 指向 `.build/.../debug/claude-swap-menu`（§4.1）。能跑、能自启、能崩溃重启。代价：§3 列举的所有"无 bundle ID"脆弱点全部保留；且构建产物路径在 debug/release 切换时易变，LaunchAgent 的 `Program` 路径需同步更新。**仅建议作为开发期临时形态**。

---

## 6. 课题 5：菜单栏图标显示与点击响应（顺带确认）

- **创建调用成功**：现有 `main.swift` 的 `NSStatusBar.system.statusItem(withLength:)` 在实测中未崩溃、进程持续运行，`lsappinfo` 显示 `type=UIElement`——间接确认 status item 已被 WindowServer 接受。
- **点击响应**：因现有代码 `statusItem.menu = menu` 已绑定 `NSMenu`，点击状态图标会由 AppKit 直接弹出该菜单（不依赖 target/action），属 AppKit 内建行为，应正常。target-action 那条路径目前因 `button.target` 赋值时序问题暂时失效（§3.3），主 agent 实现时修正即可。
- **运行循环**：`app.run()` 阻塞前台运行，持续处理菜单事件；无 .app bundle 不影响事件分发。
- 建议：主 agent 在交互终端做一次 30 秒目视确认（见 §7）。

---

## 7. 推荐方案与主 agent 行动项

### 7.1 最终推荐

**形态**：SwiftPM 编译裸二进制 + **手工最小 .app bundle 包装**（§5）+ **LaunchAgent 自启保活**（§4.1）。三者叠加后：菜单栏常驻稳（bundle/Info.plist 消除 App Nap 与元数据空缺）、开机自启 + 崩溃重启稳（LaunchAgent）、构建仍不依赖 Xcode（SwiftPM + 手工目录 + ad-hoc codesign）。

### 7.2 主 agent 应据此调整 HLD 的要点

1. **构建产物后处理**：在 `task.md`/`hld.md` 的 build 步骤加一个"组装 .app bundle + ad-hoc 签名"的 shell 步骤（不引入 Xcode/xcodebuild）。
2. **运行时**：保留 `setActivationPolicy(.accessory)` 作为运行时双保险；`Info.plist` 的 `LSUIElement=true` 为权威声明。
3. **生命周期**：`AppDelegate` 注册 `SIGTERM` dispatch source → `app.terminate(nil)`，满足 launchd `MUST handle SIGTERM` 约束。
4. **自启安装**：提供 `install`/`uninstall` 子命令或脚本，写/删 `~/Library/LaunchAgents/com.cgy.claudeswapmenu.plist` 并 `launchctl bootstrap/bootout`。
5. **不要使用** `SMAppService`（需 Xcode/notarytool 链路，超出当前环境）。
6. **配置存储**：偏好设置用 `UserDefaults`，建议显式 `suiteName="com.cgy.claudeswapmenu"` 避免依赖可执行文件名域（与 bundle ID 解耦）。

### 7.3 验证清单（主 agent 在交互终端执行）

- [ ] `.build/.../claude-swap-menu` 直接运行 30s，肉眼确认菜单栏出现 "C🅂" 图标、点击弹出菜单。
- [ ] 组装 `.app` 后双击运行，确认 Dock 无图标 + 菜单栏图标正常。
- [ ] `codesign -dv ClaudeSwapMenu.app` 显示 `Signature=adhoc`、`Identifier=com.cgy.claudeswapmenu`。
- [ ] 安装 LaunchAgent → `launchctl bootstrap gui/$(id -u) ...` → 注销重登或 `launchctl kickstart` → 确认进程自启且菜单栏图标出现。
- [ ] `kill -9` 杀进程 → 确认 launchd 在 ~10s 内重启（`KeepAlive` 生效）。
- [ ] 系统设置 → 登录项 →“允许在后台”出现 `com.cgy.claudeswapmenu` 开关。

---

## 8. 风险登记

| 风险 | 影响 | 缓解 |
|:---|:---|:---|
| 无 Xcode，无法 xcodebuild/Notarize | 不能做带签名/公证分发 | 本机自用周期内接受 ad-hoc；未来分发再装 Xcode |
| 拷贝进 .app 的二进制与 SwiftPM 产物解耦，构建改 release 路径易漏更新 | .app 内二进制过期 | 组装脚本从固定变量取产物路径；CI 化时统一 `swift build -c release` |
| LaunchAgent `KeepAlive=true` + 程序秒崩 → throttle 10s | 崩溃重启有延迟 | 用 `KeepAlive={SuccessfulExit:false}` 避免正常退出也重启；调试期先关 KeepAlive |
| `Program` 路径硬编码绝对路径，换机器失效 | 跨机不可移植 | 用 `~` 相对不行（LaunchAgent 需绝对路径）→ 安装脚本里用 `realpath` 生成 |
| App Nap 判据对无 bundle 进程未文档化 | 长期后台可能被抑制定时器 | 已用 `NSAppSleepDisabled=true`（需 .app）+ 维持一个低频定时器（保持活跃）双保险 |
| 系统升级（macOS 27+）可能收紧"无 bundle 不允许 UIElement 登记" | 未来可能失效 | 用 .app bundle 形态即遵循苹果规范，风险最低；持续监测 |
| SwiftUI/`NSPopover` 等需 .app bundle 才稳 | 后续面板若用 popover 可能踩坑 | 本研究仅针对 NSStatusItem/NSMenu；面板实现阶段可能需复核 |

---

## 9. 参考资料

- Apple AppKit: `NSApplication`、`NSApplication.ActivationPolicy`、`NSStatusItem`、`NSStatusBar`（developer.apple.com/documentation/appkit）
- macOS man page: `launchd.plist(5)`、`launchctl(8)`
- Apple TN / Archive: LSUIElement 语义（Background-only/Agent application）
- 本机实证：`lsappinfo list/info`、`ps`、`codesign -dv`、`file`、`sw_vers`
