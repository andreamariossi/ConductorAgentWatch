import Foundation

/// User preferences, persisted to ~/.conductoragentwatch/settings.json in the exact format the
/// Electron app uses, so both apps can share the file. Unknown JSON keys are
/// preserved on save.
struct AppSettings: Equatable {
    enum Plan: String, CaseIterable, Identifiable {
        case auto
        case pro = "Pro"
        case max5 = "Max5"
        case max20 = "Max20"
        case custom = "Custom"

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .auto: return "Auto-detect"
            case .pro: return "Pro (7k tokens)"
            case .max5: return "Max5 (35k tokens)"
            case .max20: return "Max20 (140k tokens)"
            case .custom: return "Custom"
            }
        }
    }

    enum MenuBarDisplayMode: String, CaseIterable, Identifiable {
        case percentage, cost, alternate
        var id: String { rawValue }
    }

    enum CostSource: String, CaseIterable, Identifiable {
        case today
        case sessionWindow
        var id: String { rawValue }
    }

    enum WidgetScale: Double, Codable, CaseIterable, Identifiable {
        case small = 0.8
        case medium = 1.0
        case large = 1.2
        
        var id: Double { self.rawValue }
        
        var displayName: String {
            switch self {
            case .small: return "Small (80%)"
            case .medium: return "Medium (100%)"
            case .large: return "Large (120%)"
            }
        }
        
        var width: CGFloat {
            switch self {
            case .small: return 496
            case .medium: return 620
            case .large: return 744
            }
        }
        
        var height: CGFloat {
            switch self {
            case .small: return 512
            case .medium: return 640
            case .large: return 768
            }
        }
    }

    var timezone: String = TimeZone.current.identifier
    var resetHour: Int = 0
    var plan: Plan = .auto
    var customTokenLimit: Int?
    var menuBarDisplayMode: MenuBarDisplayMode = .alternate
    var menuBarCostSource: CostSource = .today
    var menuBarShowAllAgents: Bool = false
    /// Fallback polling interval (seconds). ConductorAgentWatch-Swift extension key.
    var refreshIntervalSeconds: Int = 60
    var showDesktopWidget: Bool = true
    var widgetScale: WidgetScale = .medium
    var widgetWidth: CGFloat = 620
    var widgetHeight: CGFloat = 640
    var widgetX: CGFloat?
    var widgetY: CGFloat?

    /// Token limit used ONLY for the local-estimation fallback when the server
    /// limits endpoint is unavailable. `observedMaxBlockTokens` drives auto-detect.
    func tokenLimit(for agent: AIAgent, observedMaxBlockTokens: Int) -> Int {
        switch plan {
        case .pro:
            return agent == .claude ? 7_000 : (agent == .antigravity ? 78_000_000 : 100_000_000)
        case .max5:
            return agent == .claude ? 35_000 : (agent == .antigravity ? 390_000_000 : 250_000_000)
        case .max20:
            return agent == .claude ? 140_000 : (agent == .antigravity ? 1_560_000_000 : 500_000_000)
        case .custom:
            return max(customTokenLimit ?? 7_000, 1)
        case .auto:
            let observed = observedMaxBlockTokens
            switch agent {
            case .claude:
                if observed <= 7_000 { return 7_000 }
                if observed <= 35_000 { return 35_000 }
                if observed <= 140_000 { return 140_000 }
                return observed
            case .antigravity:
                // Calibrated against Google AI Pro's real 5h & 7d quotas using
                // real input + output + cache_read tokens from transcript.jsonl.
                return 78_000_000
            case .codex:
                return max(100_000_000, observed)
            }
        }
    }
}

/// Load/save with unknown-key preservation: the file is read as a raw dictionary,
/// known fields are extracted, and saves merge the known fields back into the raw
/// dictionary before writing.
final class SettingsManager {
    static let shared = SettingsManager()

    let settingsURL: URL
    private var rawDictionary: [String: Any] = [:]

    init() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let oldDir = home.appendingPathComponent(".ccseva")
        let oldFile = oldDir.appendingPathComponent("settings.json")
        
        let newDir = home.appendingPathComponent(".conductoragentwatch")
        settingsURL = newDir.appendingPathComponent("settings.json")
        
        try? fm.createDirectory(at: newDir, withIntermediateDirectories: true)
        
        // Migrate old settings if present and new settings don't exist
        if fm.fileExists(atPath: oldFile.path) && !fm.fileExists(atPath: settingsURL.path) {
            try? fm.copyItem(at: oldFile, to: settingsURL)
        }
    }

    func load() -> AppSettings {
        var settings = AppSettings()
        guard let data = try? Data(contentsOf: settingsURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return settings }
        rawDictionary = object

        if let tz = object["timezone"] as? String { settings.timezone = tz }
        if let hour = (object["resetHour"] as? NSNumber)?.intValue { settings.resetHour = hour }
        if let planString = object["plan"] as? String {
            settings.plan = AppSettings.Plan.allCases.first {
                $0.rawValue.lowercased() == planString.lowercased()
            } ?? .auto
        }
        if let limit = (object["customTokenLimit"] as? NSNumber)?.intValue, limit > 0 {
            settings.customTokenLimit = limit
        }
        if let mode = object["menuBarDisplayMode"] as? String,
           let parsed = AppSettings.MenuBarDisplayMode(rawValue: mode) {
            settings.menuBarDisplayMode = parsed
        }
        if let source = object["menuBarCostSource"] as? String,
           let parsed = AppSettings.CostSource(rawValue: source) {
            settings.menuBarCostSource = parsed
        }
        if let showAll = object["menuBarShowAllAgents"] as? Bool {
            settings.menuBarShowAllAgents = showAll
        }
        if let interval = (object["refreshIntervalSeconds"] as? NSNumber)?.intValue, interval >= 10 {
            settings.refreshIntervalSeconds = interval
        }
        if let showWidget = object["showDesktopWidget"] as? Bool {
            settings.showDesktopWidget = showWidget
        }
        if let scaleVal = (object["widgetScale"] as? NSNumber)?.doubleValue,
           let parsed = AppSettings.WidgetScale(rawValue: scaleVal) {
            settings.widgetScale = parsed
        }
        if let w = (object["widgetWidth"] as? NSNumber)?.doubleValue {
            settings.widgetWidth = CGFloat(w)
        }
        if let h = (object["widgetHeight"] as? NSNumber)?.doubleValue {
            settings.widgetHeight = CGFloat(h)
        }
        if let x = (object["widgetX"] as? NSNumber)?.doubleValue {
            settings.widgetX = CGFloat(x)
        }
        if let y = (object["widgetY"] as? NSNumber)?.doubleValue {
            settings.widgetY = CGFloat(y)
        }
        return settings
    }

    func save(_ settings: AppSettings) {
        // Re-read the file first so keys edited externally since launch (e.g. by
        // the Electron app sharing this file) aren't clobbered by a stale
        // snapshot; read errors are ignored and the in-memory dictionary kept.
        if let data = try? Data(contentsOf: settingsURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            rawDictionary = object
        }

        rawDictionary["timezone"] = settings.timezone
        rawDictionary["resetHour"] = settings.resetHour
        rawDictionary["plan"] = settings.plan.rawValue
        if let limit = settings.customTokenLimit {
            rawDictionary["customTokenLimit"] = limit
        } else {
            rawDictionary.removeValue(forKey: "customTokenLimit")
        }
        rawDictionary["menuBarDisplayMode"] = settings.menuBarDisplayMode.rawValue
        rawDictionary["menuBarCostSource"] = settings.menuBarCostSource.rawValue
        rawDictionary["menuBarShowAllAgents"] = settings.menuBarShowAllAgents
        rawDictionary["refreshIntervalSeconds"] = settings.refreshIntervalSeconds
        rawDictionary["showDesktopWidget"] = settings.showDesktopWidget
        rawDictionary["widgetScale"] = settings.widgetScale.rawValue
        rawDictionary["widgetWidth"] = settings.widgetWidth
        rawDictionary["widgetHeight"] = settings.widgetHeight
        if let x = settings.widgetX {
            rawDictionary["widgetX"] = x
        }
        if let y = settings.widgetY {
            rawDictionary["widgetY"] = y
        }

        guard let data = try? JSONSerialization.data(
            withJSONObject: rawDictionary, options: [.prettyPrinted, .sortedKeys]
        ) else { return }
        try? data.write(to: settingsURL, options: .atomic)
    }
}
