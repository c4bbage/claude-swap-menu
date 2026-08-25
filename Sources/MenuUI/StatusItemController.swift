import AppKit

/// 状态栏用文字而非颜色区分状态（色盲不友好 + NSStatusItem 色块本身也不直观）：
/// 标题是当前账号 5h 用量百分比，紧张时加 `!` 后缀。
/// 状态之间的视觉区分靠**图标形状**而不是颜色——图标始终是系统模板图（单色、透明背景，
/// 自动适配菜单栏浅色/深色，不填色块），不同状态换不同 SF Symbol，颜色维度完全不用，
/// 符合「不能用颜色展示」的要求。图标统一用 `.circle` 结尾的符号，视觉上都带一圈细框，
/// 不是裸的字母/图形（名字都在本机验证过真实存在，不是瞎猜的候选）。
///
/// 没有直接用 Claude 官方图标：这是非官方第三方工具，还管着真实账号切换，
/// 菜单栏顶着和官方完全一样的图标容易被误认成 Anthropic 自己的产品，属于品牌误导风险，不做。
@MainActor
final class StatusItemController {

    private let statusItem: NSStatusItem
    private var _button: NSStatusBarButton?

    init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        _button = statusItem.button
        showNoData()
    }

    /// `percentText` 传 nil 表示当前账号没有可用快照（即便 state != .noData，例如刚导入还没查过）。
    /// `resetText`（如 "1h19m"）拼进 tooltip——鼠标悬停在图标上不用点开菜单就知道
    /// 什么时候恢复（反馈里两次问到"不知道什么时候恢复"，之前这个信息只在展开菜单才看得到）。
    func update(state: ActiveState, percentText: String?, resetText: String? = nil) {
        guard let btn = _button else { return }
        switch state {
        case .noData:
            setIcon(btn, symbol: "questionmark.circle", title: "—", tooltip: "No data")
        case .sufficient:
            setIcon(btn, symbol: "checkmark.circle", title: percentText ?? "—", tooltip: "Sufficient", resetText: resetText)
        case .tight:
            setIcon(btn, symbol: "exclamationmark.circle", title: "\(percentText ?? "—")!", tooltip: "Tight — consider switching", resetText: resetText)
        // 打满和"紧张"不能共用一个图标：前者是已经发不出请求、必须换号或等重置，
        // 后者只是提醒。沿用"形状区分 + 文字后缀"的既有约定，不引入颜色维度。
        case .limited:
            setIcon(btn, symbol: "xmark.circle", title: "\(percentText ?? "—")!!", tooltip: "Limit reached — switch account or wait for reset", resetText: resetText)
        }
    }

    func showOperating() {
        guard let btn = _button else { return }
        setIcon(btn, symbol: "arrow.triangle.2.circlepath.circle", title: "···", tooltip: "Operating...")
    }

    func showNoData() {
        update(state: .noData, percentText: nil)
    }

    func setMenu(_ menu: NSMenu) {
        statusItem.menu = menu
    }

    private func setIcon(_ btn: NSStatusBarButton, symbol: String, title: String, tooltip: String, resetText: String? = nil) {
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        btn.image = image
        btn.imagePosition = .imageLeading
        btn.title = " \(title)"
        var fullTooltip = "Claude Swap Menu — \(tooltip)"
        if let resetText = resetText {
            fullTooltip += " · resets in \(resetText)"
        }
        btn.toolTip = fullTooltip
    }
}
