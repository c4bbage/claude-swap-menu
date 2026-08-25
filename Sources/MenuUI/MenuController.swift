import AppKit

@MainActor
final class MenuController: NSObject, NSMenuDelegate {

    /// 菜单渲染所需的全部数据。`menuNeedsUpdate` 只读它，保证展开时能**同步**建完菜单。
    struct Model {
        var accounts: [Account] = []
        var currentId: String?
        var statuses: [String: AccountStatus] = [:]
        var snapshots: [String: (snapshot: UsageSnapshot?, fetchedAt: Int64?)] = [:]
    }

    private var menu: NSMenu
    private weak var _coordinator: AppCoordinator?
    private var model = Model()
    private var refreshTask: Task<Void, Never>?

    override init() {
        menu = NSMenu()
        self._coordinator = nil
        super.init()
        menu.delegate = self
    }

    init(coordinator: AppCoordinator) {
        menu = NSMenu()
        self._coordinator = coordinator
        super.init()
        menu.delegate = self
    }

    func setCoordinator(_ coordinator: AppCoordinator) {
        _coordinator = coordinator
        rebuildMenu()
    }

    func getNSMenu() -> NSMenu {
        menu
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        // 用手上已有的镜像同步建完，别让菜单空着等异步结果（audit P2-11）；
        // 同时后台拉一次新数据，菜单开着时会就地刷新。
        buildItems()
        rebuildMenu()
    }

    /// 异步拉取最新账号/用量镜像，完成后重建菜单。
    @objc func rebuildMenu() {
        guard let coordinator = _coordinator else { return }
        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            await coordinator.reconcileCurrentAccount()
            let accounts = await coordinator.currentAccounts()
            let currentId = await coordinator.currentAccountId()
            let statuses = await coordinator.accountsStatus()
            let snapshots = await self.collectSnapshots(coordinator: coordinator, accounts: accounts)
            guard !Task.isCancelled else { return }
            self.model = Model(
                accounts: accounts,
                currentId: currentId,
                statuses: statuses,
                snapshots: snapshots
            )
            self.buildItems()
        }
    }

    private func collectSnapshots(
        coordinator: AppCoordinator,
        accounts: [Account]
    ) async -> [String: (snapshot: UsageSnapshot?, fetchedAt: Int64?)] {
        var result: [String: (snapshot: UsageSnapshot?, fetchedAt: Int64?)] = [:]
        await withTaskGroup(of: (String, (snapshot: UsageSnapshot?, fetchedAt: Int64?)).self) { group in
            for acct in accounts {
                group.addTask {
                    let snap = await coordinator.cachedSnapshot(for: acct.accountId)
                    return (acct.accountId, snap)
                }
            }
            for await (id, snap) in group {
                result[id] = snap
            }
        }
        return result
    }

    // MARK: - Menu construction

    private func buildItems() {
        menu.removeAllItems()

        // 当前账号摘要
        //
        // 重置倒计时放进这一行，不再只藏在展开子菜单里——反馈里两次问到"不知道什么时候恢复"，
        // 之前这个信息只在每个账号的子菜单里，得多点一层才看得到，摆在最顶上一眼可见更合适。
        if let accId = model.currentId, let entry = model.snapshots[accId], let snapshot = entry.snapshot {
            let currentLabel = model.accounts.first(where: { $0.accountId == accId })?.displayLabel ?? "Current"
            var summaryTitle = "\(currentLabel)   "
            // 两个窗口一视同仁地渲染：7d 以前只印一个光秃秃的百分比，既没有重置倒计时
            // 也没有"打满了"的说法——周额度打满时用户在这一行看到的是 "7d 100%"，
            // 跟 "7d 98%" 长得几乎一样，可这两者一个是完全发不出请求、一个还能继续用。
            let verdicts = StateClassifier().verdicts(snapshot: snapshot, fetchedAt: entry.fetchedAt ?? 0)
            summaryTitle += verdicts.map(Self.summaryFragment).joined(separator: "  ·  ")
            if let tier = snapshot.tier {
                summaryTitle += "  ·  \(tier)"
            }
            let summaryItem = disabledItem(summaryTitle)
            summaryItem.image = symbolImage("gauge.medium")
            menu.addItem(summaryItem)
        } else {
            let item = disabledItem("No usage data yet")
            item.image = symbolImage("questionmark.circle")
            menu.addItem(item)
        }
        menu.addItem(NSMenuItem.separator())

        for acct in model.accounts {
            menu.addItem(buildAccountRow(
                account: acct,
                isCurrent: acct.accountId == model.currentId,
                status: model.statuses[acct.accountId],
                snapshot: model.snapshots[acct.accountId]
            ))
        }

        menu.addItem(NSMenuItem.separator())
        menu.addItem(actionItem("Import Current Session", #selector(menuImportCurrentSession)))
        menu.addItem(actionItem("Manage Accounts...", #selector(menuManageAccounts)))

        menu.addItem(NSMenuItem.separator())
        menu.addItem(actionItem("Refresh Now", #selector(menuRefreshNow)))
        menu.addItem(buildSettingsRow())

        menu.addItem(NSMenuItem.separator())
        menu.addItem(actionItem("Quit", #selector(menuQuit), keyEquivalent: "q"))
    }

    /// 设置项：自动刷新开关 + 间隔（contracts §1 要求 menu-ui 读写这两个键）。
    private func buildSettingsRow() -> NSMenuItem {
        let item = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let sub = NSMenu()

        let toggle = actionItem("Auto Refresh", #selector(toggleAutoRefresh))
        toggle.state = AppScheduler.autoRefreshEnabled ? .on : .off
        sub.addItem(toggle)

        sub.addItem(NSMenuItem.separator())
        sub.addItem(disabledItem("Interval"))

        let current = AppScheduler.refreshIntervalSec
        for minutes in [5, 10, 30, 60] {
            let entry = actionItem("\(minutes) min", #selector(setInterval(_:)))
            entry.representedObject = minutes * 60
            entry.state = (current == minutes * 60) ? .on : .off
            sub.addItem(entry)
        }

        item.submenu = sub
        return item
    }

    private func buildAccountRow(
        account: Account,
        isCurrent: Bool,
        status: AccountStatus?,
        snapshot: (snapshot: UsageSnapshot?, fetchedAt: Int64?)?
    ) -> NSMenuItem {
        let item = NSMenuItem()

        // 当前账号用打勾图标代替原来的 "●" 文字前缀——形状区分，不涉及颜色。
        item.image = symbolImage(isCurrent ? "checkmark.circle.fill" : "circle")

        var label = account.displayLabel
        // 折叠状态下每个账号只有一行、只放得下一个数字，那就放真正卡住它的那个窗口
        // （`governing`）：7d 打满而 5h 只用了 11% 时，这里印 11% 会让人以为这个账号
        // 随便用——它恰恰是现在最不能选的那个。
        if let snap = snapshot?.snapshot,
           let verdict = StateClassifier().governing(snapshot: snap, fetchedAt: snapshot?.fetchedAt ?? 0) {
            if verdict.isStale {
                label += "   \(Self.staleResetText(verdict.window))"
            } else {
                let percent = Self.percentText(verdict.window.usedPercent)
                label += verdict.label == "5h" ? "   \(percent)" : "   \(verdict.label) \(percent)"
                if verdict.state == .limited { label += "  ·  limit reached" }
            }
        }
        if status?.needsReauth == true { label += "  ·  needs re-auth" }
        if status?.probePending == true { label += "  ·  pending" }
        item.title = label

        let subMenu = NSMenu()

        if let snap = snapshot?.snapshot {
            // 官方接口目前没有回过 tier 字段（实测 usage_cache.json 里 tier 一直是 nil），
            // 与其每行都显示一句没信息量的 "Tier: Unknown"，不如干脆不显示这一行。
            if let tier = snap.tier {
                subMenu.addItem(disabledItem("Tier: \(tier)"))
            }
            subMenu.addItem(usageBar(window: snap.shortWindow, label: "5h", fetchedAt: snapshot?.fetchedAt))
            if let long = snap.longWindow {
                subMenu.addItem(usageBar(window: long, label: "7d", fetchedAt: snapshot?.fetchedAt))
            } else {
                subMenu.addItem(disabledItem("  7d  No data"))
            }
            if let fetchedAt = snapshot?.fetchedAt {
                subMenu.addItem(disabledItem("Updated \(Self.ageText(sinceEpochMillis: fetchedAt))"))
            }
        } else {
            let noDataItem = disabledItem("No data")
            noDataItem.state = .mixed
            subMenu.addItem(noDataItem)
        }

        if !isCurrent {
            subMenu.addItem(NSMenuItem.separator())
            let switchItem = actionItem("Switch to this account", #selector(switchAccount(_:)))
            switchItem.representedObject = account.accountId
            subMenu.addItem(switchItem)

            subMenu.addItem(NSMenuItem.separator())
            let removeItem = actionItem("Remove account", #selector(removeAccount(_:)))
            removeItem.representedObject = account.accountId
            subMenu.addItem(removeItem)
        }

        item.submenu = subMenu
        return item
    }

    /// 窗口已经过了自己的重置时间、但这份快照是重置前抓的时，不再显示那个已知过期的
    /// 百分比（可能还是三位数的超额值）——改成明确说"已重置、等新数据"。
    private func usageBar(window: Window, label: String, fetchedAt: Int64?) -> NSMenuItem {
        if window.isStalePastReset(fetchedAt: fetchedAt ?? 0) {
            let at = window.resetsAt.map { " (\(Self.momentText(epochSeconds: $0)))" } ?? ""
            return disabledItem("  \(label)  \(Self.staleResetText(window))\(at) — awaiting fresh data")
        }
        let bar = Self.visualBar(chars: 20, percent: window.usedPercent)
        var title = "  \(label) [\(bar)] \(Self.percentText(window.usedPercent))"
        // 顺序依赖：上面的 isStalePastReset 已经提前 return 了，所以走到这里的百分比
        // 一定还代表当前窗口，直接比阈值是安全的。谁要是把那个提前返回挪走/挪后，
        // 这里就会给一份已知过期的数字盖 LIMIT 章。
        if window.usedPercent >= StateClassifier.limitedPercent { title += " LIMIT" }
        if let resetsAt = window.resetsAt, let reset = Self.resetText(epochSeconds: resetsAt) {
            title += "  ↻ \(reset)"
        }
        return disabledItem(title)
    }

    // MARK: - Item factories
    //
    // target 必须显式指向 self：target=nil 的 action 走响应链，
    // 而 MenuController 不在 LSUIElement 应用的响应链上，点了不会有任何反应。

    private func actionItem(_ title: String, _ selector: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    /// 模板图（单色，自动适配菜单栏浅色/深色），只用来做形状区分，不带颜色语义。
    private func symbolImage(_ name: String, pointSize: CGFloat = 13) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: - Actions

    @objc func menuImportCurrentSession() {
        guard let coordinator = _coordinator else { return }
        Task { @MainActor in
            let result = await coordinator.importCurrentSession()
            switch result {
            case .success(let acct):
                coordinator.showMessage("Imported current session: \(acct.displayLabel)")
            case .failure(let err):
                coordinator.showError(err.errorDescription ?? "Import failed")
            }
            self.rebuildMenu()
        }
    }

    @objc func menuManageAccounts() {
        _coordinator?.openAccountWindow()
    }

    @objc func menuRefreshNow() {
        guard let coordinator = _coordinator else { return }
        Task { @MainActor in
            await coordinator.refreshNow()
            self.rebuildMenu()
        }
    }

    @objc func toggleAutoRefresh() {
        guard let coordinator = _coordinator else { return }
        Task { @MainActor in
            await coordinator.setAutoRefresh(!AppScheduler.autoRefreshEnabled)
            self.buildItems()
        }
    }

    @objc func setInterval(_ sender: NSMenuItem) {
        guard let coordinator = _coordinator,
              let seconds = sender.representedObject as? Int else { return }
        Task { @MainActor in
            await coordinator.setRefreshInterval(seconds)
            self.buildItems()
        }
    }

    @objc func switchAccount(_ sender: NSMenuItem) {
        guard let coordinator = _coordinator,
              let accountId = sender.representedObject as? String else { return }
        Task { @MainActor in
            let result = await coordinator.applySwitch(accountId: accountId)
            switch result {
            case .success:
                coordinator.showMessage("Switched account")
            case .failure(let err):
                coordinator.showError(err.errorDescription ?? "Switch failed")
            }
            self.rebuildMenu()
        }
    }

    @objc func removeAccount(_ sender: NSMenuItem) {
        guard let coordinator = _coordinator,
              let accountId = sender.representedObject as? String else { return }
        Task { @MainActor in
            do {
                try await coordinator.removeAccount(accountId: accountId)
                coordinator.showMessage("Account removed")
            } catch {
                coordinator.showError((error as? LocalizedError)?.errorDescription ?? "Failed to remove account")
            }
            self.rebuildMenu()
        }
    }

    @objc func menuQuit() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Formatting (纯函数，可测)

    /// 摘要行里单个窗口的文案：`5h 11% (↻ 1h20m)`。
    /// 打满时补一个 "LIMIT" —— 只印 100% 容易被读成"快满了"，实际含义是现在一个
    /// 请求都发不出去，必须换账号或者等重置。
    static func summaryFragment(_ verdict: StateClassifier.WindowVerdict) -> String {
        if verdict.isStale { return "\(verdict.label) \(staleResetText(verdict.window))" }
        var text = "\(verdict.label) \(percentText(verdict.window.usedPercent))"
        if verdict.state == .limited { text += " LIMIT" }
        if let resetsAt = verdict.window.resetsAt, let reset = resetText(epochSeconds: resetsAt) {
            text += " (↻ \(reset))"
        }
        return text
    }

    /// usedPercent 量纲为 0–100，直接取整显示。
    static func percentText(_ usedPercent: Double) -> String {
        "\(Int(usedPercent.rounded()))%"
    }

    static func visualBar(chars: Int, percent: Double) -> String {
        let clamped = min(max(percent, 0), 100)
        let filled = Int((clamped / 100.0 * Double(chars)).rounded())
        return String(repeating: "█", count: filled) + String(repeating: "░", count: chars - filled)
    }

    /// resetsAt 是 epoch **秒**。
    static func resetText(epochSeconds: Int64, now: Date = Date()) -> String? {
        let remaining = Double(epochSeconds) - now.timeIntervalSince1970
        guard remaining > 0 else { return nil }
        let hours = Int(remaining) / 3600
        let minutes = (Int(remaining) % 3600) / 60
        return hours > 0 ? "\(hours)h\(String(format: "%02d", minutes))m" : "\(minutes)m"
    }

    /// 已经**过去**的重置时刻还剩多久之前，如 "2h10m"。`resetText` 只处理未来时刻
    /// （倒计时），过去的一律返回 nil——而"这个窗口是什么时候重置的"恰恰是用户会问的
    /// 问题（真机原话："reset 的时候是什么时候？"），数据一直在缓存里躺着，只是没印出来。
    static func elapsedText(sinceEpochSeconds: Int64, now: Date = Date()) -> String {
        let elapsed = max(0, now.timeIntervalSince1970 - Double(sinceEpochSeconds))
        let hours = Int(elapsed) / 3600
        let minutes = (Int(elapsed) % 3600) / 60
        return hours > 0 ? "\(hours)h\(String(format: "%02d", minutes))m" : "\(minutes)m"
    }

    /// 重置时刻的钟点文案：当天只印时分（`14:10`），跨天补上日期（`8/22 04:20`）——
    /// 光印 "04:20" 在一条 83 小时前重置的记录上是误导。
    static func momentText(epochSeconds: Int64, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: Double(epochSeconds))
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "M/d HH:mm"
        return f.string(from: date)
    }

    /// 一个已知过期窗口的短文案：`reset 2h10m ago`（重置时刻未知时退回 `reset`）。
    /// 用"多久之前"而不是钟点，是因为放在账号行里 `reset 14:10` 会被读成"14:10 才重置"。
    static func staleResetText(_ window: Window, now: Date = Date()) -> String {
        guard let resetsAt = window.resetsAt else { return "reset" }
        return "reset \(elapsedText(sinceEpochSeconds: resetsAt, now: now)) ago"
    }

    /// fetchedAt 是本地写入时间，epoch **毫秒**。
    static func ageText(sinceEpochMillis: Int64, now: Date = Date()) -> String {
        let ageSec = now.timeIntervalSince1970 - Double(sinceEpochMillis) / 1000.0
        if ageSec < 60 { return "just now" }
        if ageSec < 3600 { return "\(Int(ageSec / 60))m ago" }
        return "\(Int(ageSec / 3600))h ago"
    }
}
