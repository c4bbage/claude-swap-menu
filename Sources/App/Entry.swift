import AppKit
import Foundation

@main
struct ClaudeSwapMenuApp {
    /// 持有 dispatch source，否则一出作用域就被释放、信号处理随之失效。
    nonisolated(unsafe) static var sigtermSource: DispatchSourceSignal?

    /// launchd KeepAlive 下 `launchctl bootout` 会发 SIGTERM，需要走 NSApp.terminate 优雅退出。
    ///
    /// 早期实现把它挂在文件级 `private let` 全局上——Swift 全局是惰性初始化，
    /// 全项目没有任何地方引用它，构造函数从不执行；且用的是 SIG_DFL，
    /// 默认动作会抢在 dispatch source 之前杀掉进程（audit P1-4）。
    static func installSigtermHandler() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                NSApplication.shared.terminate(nil)
            }
        }
        source.resume()
        sigtermSource = source
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        installSigtermHandler()

        let statusItemController = StatusItemController()
        let menuController = MenuController()
        let accountWindowController = AccountWindowController()

        statusItemController.setMenu(menuController.getNSMenu())

        let appDelegate = AppDelegate()
        app.delegate = appDelegate

        let ac = AccountCredentials()

        Task { @MainActor in
            let us = await UsageService.create(accountCredentials: ac)
            let scheduler = AppScheduler.create()
            await scheduler.initialize(accountCredentials: ac, usageService: us)

            do {
                try await ac.initialize()
                // 早期版本删账号时不清用量缓存，`usage_cache.json` 会留下已删账号的
                // 孤儿条目。启动时按账号库对一遍，顺手收拾掉历史遗留。
                await us.pruneCache(keeping: await ac.listAccounts().map { $0.accountId })
                menuController.rebuildMenu()
            } catch {
                print("Warning: Failed to load account vault: \(error)")
            }

            let coordinator = AppCoordinator(
                accountCredentials: ac,
                usageService: us,
                scheduler: scheduler,
                statusItemController: statusItemController,
                menuController: menuController,
                accountWindowController: accountWindowController
            )

            menuController.setCoordinator(coordinator)
            accountWindowController.setCoordinator(coordinator)
            appDelegate.setCoordinator(coordinator)

            await scheduler.start()

            statusItemController.showNoData()
            menuController.rebuildMenu()

            Task {
                for await state in scheduler.activeState {
                    await coordinator.setActiveState(state)
                }
            }
        }

        app.run()
    }
}
