import Foundation
import AppKit

@MainActor
final class AppCoordinator: @unchecked Sendable {

    private let _accountCredentials: AccountCredentials
    private let _usageService: UsageService
    private let _scheduler: AppSchedulerFacade
    private let _statusItemController: StatusItemController
    private let _menuController: MenuController
    private let _accountWindowController: AccountWindowController

    private var _currentActiveState: ActiveState = .noData
    private var _isOperating: Bool = false

    init(
        accountCredentials: AccountCredentials,
        usageService: UsageService,
        scheduler: AppSchedulerFacade,
        statusItemController: StatusItemController,
        menuController: MenuController,
        accountWindowController: AccountWindowController
    ) {
        self._accountCredentials = accountCredentials
        self._usageService = usageService
        self._scheduler = scheduler
        self._statusItemController = statusItemController
        self._menuController = menuController
        self._accountWindowController = accountWindowController
    }

    func openAccountWindow() {
        _accountWindowController.showRefreshed()
    }

    func setActiveState(_ state: ActiveState) async {
        _currentActiveState = state
        _isOperating = false
        let info = await currentUsageInfo()
        _statusItemController.update(state: state, percentText: info.percentText, resetText: info.resetText)
        _menuController.rebuildMenu()
    }

    func setOperating(_ operating: Bool) async {
        _isOperating = operating
        if operating {
            _statusItemController.showOperating()
        } else {
            let info = await currentUsageInfo()
            _statusItemController.update(state: _currentActiveState, percentText: info.percentText, resetText: info.resetText)
        }
    }

    /// 状态栏文字用当前账号的用量百分比取代色块；重置倒计时放进 tooltip——
    /// 反馈里两次问到"不知道什么时候恢复"，鼠标悬停在图标上就该能看到，不用等展开菜单。
    ///
    /// 显示哪个窗口由 `StateClassifier.governing` 决定，不再写死 5h：7d 打满而 5h 只用了
    /// 11% 时，状态栏顶着 "11%" 是在骗人——那一刻真正卡住你的是 7d，就显示 7d 的数字和
    /// 它的重置倒计时，并且加上 "7d " 前缀说明这不是默认的 5h 口径。
    private func currentUsageInfo() async -> (percentText: String?, resetText: String?) {
        guard let cid = await _accountCredentials.currentId() else { return (nil, nil) }
        let snap = await _usageService.cachedSnapshot(for: cid)
        guard let snapshot = snap.snapshot,
              let verdict = StateClassifier().governing(snapshot: snapshot, fetchedAt: snap.fetchedAt ?? 0)
        else { return (nil, nil) }
        // 窗口已经过了自己的重置时间、但这份快照是重置前抓的：不再显示那个已知过期的
        // 百分比——退回 "—" 占位符（跟 no-data 状态复用同一套 UI，不额外编新字符串）。
        if verdict.isStale { return (nil, nil) }
        let percent = MenuController.percentText(verdict.window.usedPercent)
        let percentText = verdict.label == "5h" ? percent : "\(verdict.label) \(percent)"
        let resetText = verdict.window.resetsAt.flatMap { MenuController.resetText(epochSeconds: $0) }
        return (percentText, resetText)
    }

    var currentActiveState: ActiveState {
        _currentActiveState
    }

    func currentAccounts() async -> [Account] {
        await _accountCredentials.listAccounts()
    }

    func currentAccountId() async -> String? {
        await _accountCredentials.currentId()
    }

    /// 校正当前账号跟 Claude Code 官方 Keychain 是否还对得上（用户可能绕开本 app 直接
    /// logout/换账号，或者 Claude Code 自己静默轮换了 refresh_token）。菜单/账号管理
    /// 窗口每次刷新前调用，本地读比对，零网络请求（可能触发的探针请求见
    /// `AccountCredentials.reconcileCurrentAccount` 注释）。
    ///
    /// 账号身份换了（`_currentId` 指向了新账号）时顺带补一次 `refreshNow()`——理由同
    /// `applySwitch`/`importCurrentSession`：不补的话，usage-service 里存的还是这个
    /// 账号上次是"当前账号"时留下的旧缓存，账号认对了、状态栏上的数字却还是旧的，
    /// 得等下一次低频 tick 才会跟上，真机复现过这个错位。
    func reconcileCurrentAccount() async {
        let changed = await _accountCredentials.reconcileCurrentAccount()
        if changed {
            await _scheduler.refreshNow()
        }
    }

    func accountsStatus() async -> [String: AccountStatus] {
        await _accountCredentials.accountsStatus()
    }

    func cachedSnapshot(for accountId: String) async -> (snapshot: UsageSnapshot?, fetchedAt: Int64?) {
        await _usageService.cachedSnapshot(for: accountId)
    }

    func usageState(for accountId: String) async -> UsageState {
        await _scheduler.usageState(for: accountId)
    }

    func applySwitch(accountId: String) async -> Result<Void, SwitchError> {
        await setOperating(true)
        let result = await _accountCredentials.applySwitch(accountId: accountId)
        // 切换成功后立刻查一次用量——不这么做的话，新账号在状态栏/菜单上要等到
        // 下一次低频 tick（默认 10 分钟）才有数据，用户会以为切换没生效。
        if case .success = result {
            await _scheduler.refreshNow()
        }
        await setOperating(false)
        _menuController.rebuildMenu()
        return result
    }

    func importCurrentSession() async -> Result<Account, ImportError> {
        await setOperating(true)
        let result = await _accountCredentials.importCurrentSession()
        // 导入成功后同样立刻刷新一次，理由同 applySwitch：不然新账号要等下一次
        // 低频 tick 才有用量数据，状态栏/菜单在此之前一直显示「无数据」。
        if case .success = result {
            await _scheduler.refreshNow()
        }
        await setOperating(false)
        _menuController.rebuildMenu()
        return result
    }

    func removeAccount(accountId: String) async throws {
        try await _accountCredentials.removeAccount(accountId: accountId)
        // 账号库是权威状态，删掉之后用量缓存和调度器内存里的镜像也要跟着清，
        // 否则 usage_cache.json 会留下孤儿条目（真机上已经攒了一条）。
        await _usageService.forget(accountId: accountId)
        await _scheduler.forget(accountId: accountId)
        _menuController.rebuildMenu()
    }

    func refreshNow() async {
        await setOperating(true)
        await _scheduler.refreshNow()
        await setOperating(false)
    }

    // MARK: - Settings (contracts §1: menu-ui 读写 autoRefreshEnabled / refreshIntervalSec)

    func setAutoRefresh(_ enabled: Bool) async {
        AppScheduler.autoRefreshEnabled = enabled
        if enabled {
            await _scheduler.start()
        } else {
            await _scheduler.stop()
        }
    }

    func setRefreshInterval(_ seconds: Int) async {
        AppScheduler.refreshIntervalSec = seconds
        // tick 循环在启动时读取间隔，改完要重启才生效
        guard AppScheduler.autoRefreshEnabled else { return }
        await _scheduler.stop()
        await _scheduler.start()
    }

    func showError(_ message: String, title: String = "Claude Swap Menu") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func showMessage(_ message: String, title: String = "Claude Swap Menu") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
