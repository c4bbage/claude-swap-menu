import AppKit

/// 独立的账号管理窗口：列出全部账号 + 切换 + 删除，与下拉菜单分工——
/// 下拉菜单保留日常快捷入口（导入/刷新/设置），这里做账号管理的完整视图。
///
/// **完全手工算 frame，不用 NSStackView / Auto Layout 做卡片布局**（真机反馈两次
/// 复现过卡片内容叠在一起，两版基于 NSStackView + NSBox 的实现都没能修好——
/// 嵌套 stack view 套 NSBox 自定义 contentView 时，box 该不该按 contentView 的
/// Auto Layout intrinsic size 自动撑高，行为在这个组合下不可靠，多账号时表现为
/// 卡片高度算错、内容互相压住）。这里换成每个子视图都给一个手算的 `NSRect`，
/// 纵向位置靠一个累加的 `y` 游标推进，没有任何隐式尺寸协商，不存在"算错"的可能——
/// 唯一的代价是账号信息展示的字段变了要跟着改对应的高度常量，不如 Auto Layout 灵活，
/// 但换来了确定性：这份代码本身即是布局结果，不用祈祷约束求解器给出预期答案。
@MainActor
final class AccountWindowController: NSWindowController {

    private weak var coordinator: AppCoordinator?
    private var accounts: [Account] = []
    private var currentId: String?
    private var snapshots: [String: (snapshot: UsageSnapshot?, fetchedAt: Int64?)] = [:]

    private let documentView = FlippedView()

    // MARK: - 手算布局的常量

    private static let windowMargin: CGFloat = 16
    private static let cardSpacing: CGFloat = 12
    private static let cardPadding: CGFloat = 10
    private static let headerHeight: CGFloat = 22
    private static let lineHeight: CGFloat = 16
    private static let buttonWidth: CGFloat = 70
    private static let buttonHeight: CGFloat = 22
    private static let iconSize: CGFloat = 16

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Manage Accounts"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 200)
        window.center()
        self.init(window: window)
        setupUI()
    }

    func setCoordinator(_ coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private func setupUI() {
        guard let window = window else { return }

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = documentView
        window.contentView = scrollView

        rebuild()
    }

    /// menu-ui「Manage Accounts...」入口调用；每次打开都先拉一次最新数据（账号 + 各自的用量缓存）。
    func showRefreshed() {
        guard let coordinator = coordinator else { return }
        Task { @MainActor in
            await coordinator.reconcileCurrentAccount()
            self.accounts = await coordinator.currentAccounts()
            self.currentId = await coordinator.currentAccountId()

            var snaps: [String: (snapshot: UsageSnapshot?, fetchedAt: Int64?)] = [:]
            for account in self.accounts {
                snaps[account.accountId] = await coordinator.cachedSnapshot(for: account.accountId)
            }
            self.snapshots = snaps

            self.rebuild()
            self.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// 逐张卡片手算 `NSRect`：`y` 游标从上往下推进（`FlippedView` 让原点在左上角，
    /// 加高度就是往下移，不用跟 AppKit 默认的左下角原点做换算）。
    private func rebuild() {
        documentView.subviews.forEach { $0.removeFromSuperview() }

        let scrollWidth = window?.contentView?.bounds.width ?? 480
        let cardWidth = max(380, scrollWidth - Self.windowMargin * 2 - 16) // 16pt 给可能出现的滚动条留白

        var y: CGFloat = Self.windowMargin

        if accounts.isEmpty {
            let empty = NSTextField(labelWithString: "No accounts imported yet.\nUse “Import Current Session” from the menu bar to add one.")
            empty.textColor = .secondaryLabelColor
            empty.frame = NSRect(x: Self.windowMargin, y: y, width: cardWidth, height: 40)
            documentView.addSubview(empty)
            y += 40
        } else {
            for account in accounts.sorted(by: { $0.importedAt > $1.importedAt }) {
                let cardHeight = layoutCard(for: account, x: Self.windowMargin, y: y, width: cardWidth)
                y += cardHeight + Self.cardSpacing
            }
        }

        y += Self.windowMargin - Self.cardSpacing
        documentView.frame = NSRect(x: 0, y: 0, width: scrollWidth, height: max(y, 100))
    }

    /// 画一张卡片在 `(x, y)`，返回它实际用掉的高度（调用方拿这个高度推进 `y` 游标）。
    private func layoutCard(for account: Account, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let isCurrent = account.accountId == currentId
        let usage = snapshots[account.accountId]

        // 先把要显示的每一行内容定下来，才知道卡片总高度——手算布局的核心就是
        // "内容决定高度"而不是"给定高度去挤内容"，避免任何裁切/压缩。
        var lines: [String] = []
        if let snapshot = usage?.snapshot {
            if let tier = snapshot.tier { lines.append("Tier: \(tier)") }
            lines.append(usageLineText(label: "5h", window: snapshot.shortWindow, fetchedAt: usage?.fetchedAt))
            if let long = snapshot.longWindow {
                lines.append(usageLineText(label: "7d", window: long, fetchedAt: usage?.fetchedAt))
            }
            if let fetchedAt = usage?.fetchedAt {
                lines.append("Updated \(MenuController.ageText(sinceEpochMillis: fetchedAt))")
            }
        } else {
            lines.append("No usage data yet")
        }

        let cardHeight = Self.cardPadding * 2 + Self.headerHeight + CGFloat(lines.count) * Self.lineHeight

        let box = NSBox(frame: NSRect(x: x, y: y, width: width, height: cardHeight))
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = isCurrent ? .selectedControlColor.withAlphaComponent(0.12) : .controlBackgroundColor
        box.contentViewMargins = .zero
        box.titlePosition = .noTitle
        documentView.addSubview(box)

        let content = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: cardHeight))
        box.contentView = content

        // 头部：图标 + 名字 靠左，Switch/Remove 靠右，都是绝对坐标，互不挤压。
        let headerY = Self.cardPadding
        let icon = NSImageView(frame: NSRect(x: Self.cardPadding, y: headerY + 2, width: Self.iconSize, height: Self.iconSize))
        icon.image = symbolImage(isCurrent ? "checkmark.circle.fill" : "circle", pointSize: 13)
        content.addSubview(icon)

        var titleText = account.displayLabel
        if account.status.needsReauth { titleText += "  ·  needs re-auth" }
        if account.status.probePending { titleText += "  ·  pending" }
        let titleX = Self.cardPadding + Self.iconSize + 6
        let titleWidth = width - titleX - (Self.buttonWidth * 2 + 8 + 8 + Self.cardPadding)
        let title = NSTextField(labelWithString: titleText)
        title.font = .boldSystemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: titleX, y: headerY, width: max(60, titleWidth), height: Self.headerHeight)
        content.addSubview(title)

        let switchButton = NSButton(title: "Switch", target: self, action: #selector(switchTapped(_:)))
        switchButton.bezelStyle = .rounded
        switchButton.identifier = NSUserInterfaceItemIdentifier(account.accountId)
        switchButton.isEnabled = !isCurrent
        switchButton.frame = NSRect(
            x: width - Self.cardPadding - Self.buttonWidth * 2 - 8,
            y: headerY - 2,
            width: Self.buttonWidth,
            height: Self.buttonHeight
        )
        content.addSubview(switchButton)

        let removeButton = NSButton(title: "Remove", target: self, action: #selector(removeTapped(_:)))
        removeButton.bezelStyle = .rounded
        removeButton.identifier = NSUserInterfaceItemIdentifier(account.accountId)
        removeButton.isEnabled = !isCurrent
        removeButton.frame = NSRect(
            x: width - Self.cardPadding - Self.buttonWidth,
            y: headerY - 2,
            width: Self.buttonWidth,
            height: Self.buttonHeight
        )
        content.addSubview(removeButton)

        // 用量行：一行行往下摆，字体用等宽的，用量条本身就是等宽字符画的。
        var lineY = Self.cardPadding + Self.headerHeight
        for line in lines {
            let field = NSTextField(labelWithString: line)
            field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            if line == "No usage data yet" || line.hasPrefix("Tier:") || line.hasPrefix("Updated") {
                field.textColor = .secondaryLabelColor
                field.font = .systemFont(ofSize: 11)
            }
            field.frame = NSRect(x: Self.cardPadding, y: lineY, width: width - Self.cardPadding * 2, height: Self.lineHeight)
            content.addSubview(field)
            lineY += Self.lineHeight
        }

        return cardHeight
    }

    /// 窗口已经过了自己的重置时间、但这份快照是重置前抓的时，不再显示那个已知过期的
    /// 百分比（可能还是三位数的超额值）——改成明确说"已重置、等新数据"。
    private func usageLineText(label: String, window: Window, fetchedAt: Int64?) -> String {
        if window.isStalePastReset(fetchedAt: fetchedAt ?? 0) {
            let at = window.resetsAt.map { " (\(MenuController.momentText(epochSeconds: $0)))" } ?? ""
            return "\(label)  \(MenuController.staleResetText(window))\(at) — awaiting fresh data"
        }
        let bar = MenuController.visualBar(chars: 24, percent: window.usedPercent)
        var text = "\(label)  [\(bar)]  \(MenuController.percentText(window.usedPercent))"
        // 同 MenuController.usageBar：依赖上面 isStalePastReset 的提前 return。
        if window.usedPercent >= StateClassifier.limitedPercent { text += "  LIMIT" }
        if let resetsAt = window.resetsAt, let reset = MenuController.resetText(epochSeconds: resetsAt) {
            text += "   ↻ \(reset)"
        }
        return text
    }

    private func symbolImage(_ name: String, pointSize: CGFloat = 13) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    @objc private func switchTapped(_ sender: NSButton) {
        guard let accountId = sender.identifier?.rawValue, let coordinator = coordinator else { return }
        sender.isEnabled = false
        Task { @MainActor in
            let result = await coordinator.applySwitch(accountId: accountId)
            if case .failure(let err) = result {
                coordinator.showError(err.errorDescription ?? "Switch failed")
            }
            self.showRefreshed()
        }
    }

    @objc private func removeTapped(_ sender: NSButton) {
        guard let accountId = sender.identifier?.rawValue, let coordinator = coordinator else { return }
        Task { @MainActor in
            do {
                try await coordinator.removeAccount(accountId: accountId)
            } catch {
                coordinator.showError((error as? LocalizedError)?.errorDescription ?? "Failed to remove account")
            }
            self.showRefreshed()
        }
    }
}

/// 坐标系翻转，让内容从左上角开始往下排（AppKit 默认原点在左下角）。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
