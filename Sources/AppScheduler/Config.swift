import Foundation

/// UserDefaults configuration for the scheduler.
struct Config {
    static let suiteName = "com.cgy.claudeswapmenu"

    static func userDefaults() -> UserDefaults {
        let ud = UserDefaults(suiteName: suiteName) ?? UserDefaults.standard
        ud.register(defaults: [
            "autoRefreshEnabled": UserDefaultsStandardValues.autoRefreshEnabled,
            "refreshIntervalSec": UserDefaultsStandardValues.refreshIntervalSec,
            "backoffBaseSec": UserDefaultsStandardValues.backoffBaseSec,
            "backoffCapSec": UserDefaultsStandardValues.backoffCapSec,
            "stateThreshold": UserDefaultsStandardValues.stateThreshold,
            "autoSwitchEnabled": UserDefaultsStandardValues.autoSwitchEnabled,
            "autoSwitchThreshold": UserDefaultsStandardValues.autoSwitchThreshold,
        ])
        return ud
    }

    // autoRefreshEnabled
    static var autoRefreshEnabled: Bool {
        get { userDefaults().object(forKey: "autoRefreshEnabled") as? Bool ?? UserDefaultsStandardValues.autoRefreshEnabled }
        set { userDefaults().set(newValue, forKey: "autoRefreshEnabled") }
    }

    // refreshIntervalSec
    static var refreshIntervalSec: Int {
        get {
            userDefaults().object(forKey: "refreshIntervalSec") as? Int
                ?? UserDefaultsStandardValues.refreshIntervalSec
        }
        set { userDefaults().set(newValue, forKey: "refreshIntervalSec") }
    }

    // backoffBaseSec
    static var backoffBaseSec: Int {
        get {
            userDefaults().object(forKey: "backoffBaseSec") as? Int
                ?? UserDefaultsStandardValues.backoffBaseSec
        }
        set { userDefaults().set(newValue, forKey: "backoffBaseSec") }
    }

    // backoffCapSec
    static var backoffCapSec: Int {
        get {
            userDefaults().object(forKey: "backoffCapSec") as? Int
                ?? UserDefaultsStandardValues.backoffCapSec
        }
        set { userDefaults().set(newValue, forKey: "backoffCapSec") }
    }

    // stateThreshold
    static var stateThreshold: Double {
        get {
            userDefaults().object(forKey: "stateThreshold") as? Double
                ?? UserDefaultsStandardValues.stateThreshold
        }
        set { userDefaults().set(newValue, forKey: "stateThreshold") }
    }

    // autoSwitchEnabled
    static var autoSwitchEnabled: Bool {
        get { userDefaults().object(forKey: "autoSwitchEnabled") as? Bool ?? UserDefaultsStandardValues.autoSwitchEnabled }
        set { userDefaults().set(newValue, forKey: "autoSwitchEnabled") }
    }

    // autoSwitchThreshold
    static var autoSwitchThreshold: Double {
        get {
            userDefaults().object(forKey: "autoSwitchThreshold") as? Double
                ?? UserDefaultsStandardValues.autoSwitchThreshold
        }
        set { userDefaults().set(newValue, forKey: "autoSwitchThreshold") }
    }
}

private enum UserDefaultsStandardValues {
    static let autoRefreshEnabled = true
    static let refreshIntervalSec = 600
    static let backoffBaseSec = 600
    static let backoffCapSec = 1800
    /// 紧张阈值，0–100（与 usedPercent 同量纲）
    static let stateThreshold: Double = 80.0
    static let autoSwitchEnabled = false
    /// V2 自动切换阈值，0–100
    static let autoSwitchThreshold: Double = 90.0
}
