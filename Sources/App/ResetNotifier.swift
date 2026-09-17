import Foundation
import UserNotifications
import os.log

/// 一条"这个窗口该重置了"的本地提醒。
///
/// 存在的理由（真机原话："reset 后是否自动恢复 提醒"）：菜单栏图标只反映**当前**账号，
/// 而被限流的往往恰恰是你刚切走的那个——它什么时候恢复，界面上没有任何地方会主动告诉你，
/// 只能自己记着时间点回来看一眼。
///
/// **不产生任何网络请求**：`fireAt` 完全来自已经拿到的 `resetsAt`，排程交给系统本地投递。
struct ResetAlert: Sendable, Equatable {
    let identifier: String
    let title: String
    let body: String
    let fireAt: Date
}

struct ResetAlertInput: Sendable {
    let accountId: String
    let displayLabel: String
    let snapshot: UsageSnapshot
    let fetchedAt: Int64
}

enum ResetAlertBuilder {
    /// 所有本模块排出去的通知都带这个前缀，便于只回收我们自己的那些。
    static let prefix = "reset|"

    /// 排哪些窗口：**打满的（任何窗口）+ 吃紧的 7d**。
    ///
    /// 5h 吃紧不排——它 5 小时内自己就回来了，而且 5h 会吃紧通常意味着你正在用那个账号、
    /// 状态栏上一直看得见；每个账号每 5 小时来一条通知是噪音不是信息。7d 吃紧要排：
    /// 它可能几天后才恢复，恰恰是你会记不住、又需要拿来安排的那个时间点。
    static func shouldNotify(_ verdict: StateClassifier.WindowVerdict) -> Bool {
        // 已知过期的数字不能作为"这个窗口很紧"的依据——它描述的是上一个窗口。
        if verdict.isStale { return false }
        if verdict.state == .limited { return true }
        return verdict.state == .tight && verdict.label == "7d"
    }

    static func alerts(
        for inputs: [ResetAlertInput],
        classifier: StateClassifier = StateClassifier(),
        now: Date = Date()
    ) -> [ResetAlert] {
        var out: [ResetAlert] = []
        for input in inputs {
            for verdict in classifier.verdicts(snapshot: input.snapshot, fetchedAt: input.fetchedAt, now: now) {
                guard shouldNotify(verdict), let resetsAt = verdict.window.resetsAt else { continue }
                let fireAt = Date(timeIntervalSince1970: Double(resetsAt))
                // 已经过去的重置时刻不排：系统会当场投递，等于每次刷新都弹一条陈年旧账。
                guard fireAt > now else { continue }

                // 不复用 `MenuController.percentText`：那边是 @MainActor 的，
                // 这个 builder 要能在调度器 actor 上同步跑。口径一致（0–100 取整）。
                let percent = "\(Int(verdict.window.usedPercent.rounded()))%"
                out.append(ResetAlert(
                    identifier: "\(prefix)\(input.accountId)|\(verdict.label)|\(resetsAt)",
                    title: "\(input.displayLabel) — \(verdict.label) window reset",
                    body: verdict.state == .limited
                        ? "It was at \(percent) (limit reached). That window should be reset now — switch to this account to get fresh numbers."
                        : "It was at \(percent). That window should be reset now — switch to this account to get fresh numbers.",
                    fireAt: fireAt
                ))
            }
        }
        return out
    }
}

/// `ResetAlert` 的系统排程侧。逻辑全在 `ResetAlertBuilder`（纯函数、可单测），
/// 这里只剩下与 `UNUserNotificationCenter` 打交道的部分。
final class ResetNotifier: @unchecked Sendable {
    static let shared = ResetNotifier()

    /// 用 `.notice` 而不是 `.info`：info 级不落盘，事后 `log show` 查不到，
    /// 而这条路径最需要的恰恰是"当时到底发生了什么"——授权被拒、bundle 不对、
    /// 一条都没排，从界面上全都长得一样（什么都没发生）。
    private let log = Logger(subsystem: "com.cgy.claudeswapmenu", category: "notify")

    private let lock = NSLock()
    /// 只用来保证"授权框一个进程只弹一次"。**不缓存授权结果**——见 `withAuthorization`。
    private var authorizationRequested = false

    /// 没有 bundle identifier 时（`swift run` 直接跑二进制、单测进程）
    /// `UNUserNotificationCenter.current()` 会直接崩，不是抛错——必须先挡住，
    /// 否则开发期每次 `swift run` 都会在这里炸掉。
    private var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

    /// 把当前该有的提醒同步给系统：多出来的撤掉、缺的补上、已有的原样留着
    /// （identifier 是 `账号|窗口|resetsAt` 三元组，天然幂等，重复调用不会堆积）。
    ///
    /// `hasInputs` 是"这次是真的算过了"的凭据，用来区分两种同样得到空列表的情况：
    ///   - 有账号快照、但没有一个窗口够格 → 该撤的就撤，空集合是正确答案。
    ///   - **一个快照都没有**（刚启动镜像还空着、账号库读失败）→ 什么都不做。
    /// 不区分的话，任何一次"这轮没算出东西"都会把**其它账号仍然有效的**提醒一起撤掉，
    /// 而这恰恰是最常走的那条路。
    ///
    /// 只在**确实有东西要排**的时候才申请通知权限——没有理由在用户还没有任何
    /// 吃紧账号的时候先弹一个授权框要权限。
    func sync(_ alerts: [ResetAlert], hasInputs: Bool) {
        guard isAvailable else {
            log.notice("sync skipped: no bundle identifier")
            return
        }
        guard hasInputs else {
            log.notice("sync skipped: no snapshots yet")
            return
        }

        guard !alerts.isEmpty else {
            log.notice("sync: 0 alerts qualify, purging ours")
            purgeOurPending()
            return
        }

        log.notice("sync: \(alerts.count, privacy: .public) alert(s) qualify")

        withAuthorization { [log] granted in
            guard granted else {
                log.notice("sync aborted: notification authorization not granted")
                return
            }
            // `UNUserNotificationCenter` 不是 Sendable，不能跨闭包捕获——每层各自
            // 取一次 `current()`（它返回的是同一个单例，没有额外开销）。
            UNUserNotificationCenter.current().getPendingNotificationRequests { pending in
                let center = UNUserNotificationCenter.current()
                let desired = Dictionary(alerts.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
                let ours = pending.map(\.identifier).filter { $0.hasPrefix(ResetAlertBuilder.prefix) }

                let obsolete = ours.filter { desired[$0] == nil }
                if !obsolete.isEmpty {
                    center.removePendingNotificationRequests(withIdentifiers: obsolete)
                }

                let existing = Set(ours)
                log.notice("pending ours=\(ours.count, privacy: .public) obsolete=\(obsolete.count, privacy: .public) toAdd=\(desired.keys.filter { !existing.contains($0) }.count, privacy: .public)")
                for (identifier, alert) in desired where !existing.contains(identifier) {
                    let content = UNMutableNotificationContent()
                    content.title = alert.title
                    content.body = alert.body
                    // 用日历触发器而不是 `UNTimeIntervalNotificationTrigger`：后者是相对
                    // **排程那一刻**计时的，机器睡眠期间不推进——一条 44 小时后的提醒，
                    // 中间合盖睡 8 小时就会晚 8 小时才弹。我们要的是一个确定的钟点。
                    let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
                    let components = Calendar.current.dateComponents(fields, from: alert.fireAt)
                    let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                    center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { error in
                        if let error = error {
                            log.error("schedule failed: \(error.localizedDescription, privacy: .public)")
                        } else {
                            log.notice("scheduled \(identifier, privacy: .public) at \(alert.fireAt, privacy: .public)")
                        }
                    }
                }
            }
        }
    }

    private func purgeOurPending() {
        UNUserNotificationCenter.current().getPendingNotificationRequests { pending in
            let ours = pending.map(\.identifier).filter { $0.hasPrefix(ResetAlertBuilder.prefix) }
            guard !ours.isEmpty else { return }
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ours)
        }
    }

    /// 每次都问系统要**当前**的授权状态，不缓存一次性的布尔值：用户完全可能先拒绝、
    /// 之后又在系统设置里打开——缓存 false 会让这个功能在整个进程生命周期里永久失效，
    /// 而且没有任何迹象。`getNotificationSettings` 本身不弹任何东西，只有
    /// `.notDetermined` 才会走到真正的授权请求，且一个进程只请求一次。
    private func withAuthorization(_ completion: @escaping @Sendable (Bool) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self, log] settings in
            log.notice("authorization status = \(settings.authorizationStatus.rawValue, privacy: .public)")
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                completion(true)
            case .notDetermined:
                guard let self = self else { return completion(false) }
                self.requestAuthorizationOnce(completion)
            default:
                completion(false)
            }
        }
    }

    private func requestAuthorizationOnce(_ completion: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        if authorizationRequested {
            lock.unlock()
            completion(false)
            return
        }
        authorizationRequested = true
        lock.unlock()

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { [log] granted, error in
            log.notice("requestAuthorization granted=\(granted, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
            completion(granted)
        }
    }
}
