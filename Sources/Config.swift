// Config.swift — user-facing settings, persisted in the com.lockkeeper
// defaults domain. Storage is injected: the app uses `UserDefaults.standard`,
// while tests and the preview renderer pass `InMemoryDefaults`, a
// process-local store with no disk backing — they can never read or write
// the user's real settings.

import Combine
import Foundation

/// The seven UserDefaults methods Config actually uses. `UserDefaults`
/// conforms as-is (the app's store); `InMemoryDefaults` is the test/preview
/// double.
protocol DefaultsStoring: AnyObject {
    func object(forKey defaultName: String) -> Any?
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
    func register(defaults registrationDictionary: [String: Any])
    func bool(forKey defaultName: String) -> Bool
    func integer(forKey defaultName: String) -> Int
    func string(forKey defaultName: String) -> String?
}

extension UserDefaults: DefaultsStoring {}

/// Process-local key/value store with UserDefaults semantics and no disk
/// backing at all — used by tests and the preview renderer so nothing they
/// write can ever reach `~/Library/Preferences`.
final class InMemoryDefaults: DefaultsStoring {
    private var registered: [String: Any] = [:]
    private var values: [String: Any] = [:]

    func object(forKey defaultName: String) -> Any? {
        values[defaultName] ?? registered[defaultName]
    }

    func set(_ value: Any?, forKey defaultName: String) {
        if let value { values[defaultName] = value }
        else { values.removeValue(forKey: defaultName) }
    }

    func removeObject(forKey defaultName: String) {
        values.removeValue(forKey: defaultName)
    }

    func register(defaults registrationDictionary: [String: Any]) {
        for (key, value) in registrationDictionary where registered[key] == nil {
            registered[key] = value
        }
    }

    /// Absent key reads as false; stored values honor Bool and NSNumber.
    func bool(forKey defaultName: String) -> Bool {
        switch object(forKey: defaultName) {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        default: return false
        }
    }

    /// Absent key reads as 0; stored values honor Int and NSNumber.
    func integer(forKey defaultName: String) -> Int {
        switch object(forKey: defaultName) {
        case let i as Int: return i
        case let n as NSNumber: return n.intValue
        default: return 0
        }
    }

    func string(forKey defaultName: String) -> String? {
        object(forKey: defaultName) as? String
    }
}

// Duration presets for a temporary lock override.
enum OverrideDuration: String, CaseIterable, Identifiable {
    case oneHour
    case twoHours
    case fourHours
    case endOfPeriod // until the next dayStartHour / dayEndHour boundary
    case manual      // until cleared

    var id: String { rawValue }

    var hours: Int? {
        switch self {
        case .oneHour: return 1
        case .twoHours: return 2
        case .fourHours: return 4
        case .endOfPeriod, .manual: return nil
        }
    }
}

// Duration presets for the keep-awake timer.
enum KeepAwakeDuration: String, CaseIterable, Identifiable {
    case indefinite
    case oneHour
    case twoHours
    case fiveHours
    case eightHours

    var id: String { rawValue }

    var hours: Int? {
        switch self {
        case .indefinite: return nil
        case .oneHour: return 1
        case .twoHours: return 2
        case .fiveHours: return 5
        case .eightHours: return 8
        }
    }
}

final class Config: ObservableObject {
    static let shared = Config()

    // First-run defaults: owner's standard schedule. Pickers edit the
    // schedule values directly; there is no separate template concept.
    static let presetDayStartHour = 6
    static let presetDayEndHour = 23
    static let presetACIdleMinutes = 20
    static let presetBatteryIdleMinutes = 5
    static let presetNightIdleMinutes = 10
    static let presetLowBatteryThreshold = 10

    @Published var enabled: Bool { didSet { ud.set(enabled, forKey: "enabled") } }
    @Published var keepAwake: Bool { didSet { ud.set(keepAwake, forKey: "keepAwake") } }
    // Pause keep-awake while the screens are asleep AND the network is
    // unreachable, so the Mac can actually idle-sleep when the owner is away.
    @Published var pauseWhenScreensOffOffline: Bool {
        didSet { ud.set(pauseWhenScreensOffOffline, forKey: "pauseWhenScreensOffOffline") }
    }
    // Pause keep-awake while running on battery at or below the threshold
    // (KYA's "battery override"), so a forgotten keep-awake cannot drain
    // the battery flat.
    @Published var stopOnLowBattery: Bool {
        didSet { ud.set(stopOnLowBattery, forKey: "stopOnLowBattery") }
    }
    @Published var lowBatteryThreshold: Int {
        didSet { ud.set(lowBatteryThreshold, forKey: "lowBatteryThreshold") }
    }
    @Published var dayStartHour: Int { didSet { ud.set(dayStartHour, forKey: "dayStartHour") } }
    @Published var dayEndHour: Int { didSet { ud.set(dayEndHour, forKey: "dayEndHour") } }
    // 0 means "never lock" in all three timeout values.
    @Published var acIdleMinutes: Int { didSet { ud.set(acIdleMinutes, forKey: "acIdleMinutes") } }
    @Published var batteryIdleMinutes: Int { didSet { ud.set(batteryIdleMinutes, forKey: "batteryIdleMinutes") } }
    @Published var nightIdleMinutes: Int { didSet { ud.set(nightIdleMinutes, forKey: "nightIdleMinutes") } }

    // Show the compact "20m" style timer next to the menu bar glyph.
    @Published var showTimerInMenuBar: Bool {
        didSet { ud.set(showTimerInMenuBar, forKey: "showTimerInMenuBar") }
    }

    // Name other apps that keep the display or system awake (menu bar dot,
    // tooltip line, popover list).
    @Published var showSleepBlockers: Bool {
        didSet { ud.set(showSleepBlockers, forKey: "showSleepBlockers") }
    }

    // Temporary lock override. nil = following the schedule; 0 = temporarily
    // never lock; > 0 = temporarily lock after N minutes.
    @Published var overrideIdleMinutes: Int? {
        didSet {
            if let v = overrideIdleMinutes { ud.set(v, forKey: "overrideIdleMinutes") }
            else { ud.removeObject(forKey: "overrideIdleMinutes") }
        }
    }
    // nil = override lasts until cleared manually; a date = auto-revert.
    @Published var overrideExpiresAt: Date? {
        didSet {
            if let v = overrideExpiresAt { ud.set(v, forKey: "overrideExpiresAt") }
            else { ud.removeObject(forKey: "overrideExpiresAt") }
        }
    }
    // How long a newly activated override lasts.
    @Published var overrideDurationPreset: OverrideDuration {
        didSet { ud.set(overrideDurationPreset.rawValue, forKey: "overrideDurationPreset") }
    }

    // Keep-awake timer. nil = indefinite; a date = turn keep-awake off when
    // the timestamp passes.
    @Published var keepAwakeExpiresAt: Date? {
        didSet {
            if let v = keepAwakeExpiresAt { ud.set(v, forKey: "keepAwakeExpiresAt") }
            else { ud.removeObject(forKey: "keepAwakeExpiresAt") }
        }
    }
    // Last chosen keep-awake duration, so the chips reflect the selection.
    @Published var keepAwakeDuration: KeepAwakeDuration {
        didSet { ud.set(keepAwakeDuration.rawValue, forKey: "keepAwakeDuration") }
    }

    // Every key Config may persist. Tests use this list to assert that a
    // Config over InMemoryDefaults touches nothing outside its own store.
    static let persistedKeys = [
        "enabled", "keepAwake", "pauseWhenScreensOffOffline", "stopOnLowBattery",
        "lowBatteryThreshold", "dayStartHour", "dayEndHour",
        "acIdleMinutes", "batteryIdleMinutes", "nightIdleMinutes",
        "showTimerInMenuBar", "showSleepBlockers", "overrideIdleMinutes", "overrideExpiresAt",
        "overrideDurationPreset", "keepAwakeExpiresAt", "keepAwakeDuration",
    ]

    private let ud: DefaultsStoring

    /// Injectable store: the app uses `UserDefaults.standard`, tests and the
    /// preview renderer pass a fresh `InMemoryDefaults()` (no disk backing).
    init(defaults store: DefaultsStoring = UserDefaults.standard) {
        ud = store
        ud.register(defaults: [
            "enabled": true,
            "keepAwake": false,
            "pauseWhenScreensOffOffline": false,
            "stopOnLowBattery": true,
            "lowBatteryThreshold": Self.presetLowBatteryThreshold,
            "dayStartHour": Self.presetDayStartHour,
            "dayEndHour": Self.presetDayEndHour,
            "acIdleMinutes": Self.presetACIdleMinutes,
            "batteryIdleMinutes": Self.presetBatteryIdleMinutes,
            "nightIdleMinutes": Self.presetNightIdleMinutes,
            "showTimerInMenuBar": true,
            "showSleepBlockers": true,
            "overrideDurationPreset": OverrideDuration.twoHours.rawValue,
            "keepAwakeDuration": KeepAwakeDuration.indefinite.rawValue,
        ])
        // Property observers do not fire during init, so no redundant writes.
        enabled = ud.bool(forKey: "enabled")
        keepAwake = ud.bool(forKey: "keepAwake")
        pauseWhenScreensOffOffline = ud.bool(forKey: "pauseWhenScreensOffOffline")
        stopOnLowBattery = ud.bool(forKey: "stopOnLowBattery")
        lowBatteryThreshold = ud.integer(forKey: "lowBatteryThreshold")
        dayStartHour = ud.integer(forKey: "dayStartHour")
        dayEndHour = ud.integer(forKey: "dayEndHour")
        acIdleMinutes = ud.integer(forKey: "acIdleMinutes")
        batteryIdleMinutes = ud.integer(forKey: "batteryIdleMinutes")
        nightIdleMinutes = ud.integer(forKey: "nightIdleMinutes")
        showTimerInMenuBar = ud.bool(forKey: "showTimerInMenuBar")
        showSleepBlockers = ud.bool(forKey: "showSleepBlockers")
        overrideIdleMinutes = ud.object(forKey: "overrideIdleMinutes") as? Int
        overrideExpiresAt = ud.object(forKey: "overrideExpiresAt") as? Date
        overrideDurationPreset = OverrideDuration(
            rawValue: ud.string(forKey: "overrideDurationPreset") ?? "") ?? .twoHours
        keepAwakeExpiresAt = ud.object(forKey: "keepAwakeExpiresAt") as? Date
        keepAwakeDuration = KeepAwakeDuration(
            rawValue: ud.string(forKey: "keepAwakeDuration") ?? "") ?? .indefinite
    }
}
