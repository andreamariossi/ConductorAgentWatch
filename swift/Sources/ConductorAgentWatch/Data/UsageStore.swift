import AppKit
import Combine
import Foundation

/// How the limit gauges are currently sourced.
enum LimitsState: Equatable {
    /// Server data from the OAuth usage endpoint.
    case live
    /// Local estimation (active block tokens vs configured plan limit).
    case estimated(reason: String)

    var isLive: Bool { self == .live }
}

/// Single source of truth for the app. Owns the scanner actor, the FSEvents
/// watcher, the fallback/limits timers and all derived UI state.
@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var claudeSnapshot: UsageSnapshot?
    @Published private(set) var codexSnapshot: UsageSnapshot?
    @Published private(set) var antigravitySnapshot: UsageSnapshot?
    @Published var selectedAgent: AIAgent = .claude {
        didSet {
            // Immediately refresh derived values (menu bar title, gauges)
            // so the UI feels instant when switching agents.
            didUpdate()
        }
    }
    @Published private(set) var activities: [AgentActivity] = [
        AgentActivity(agent: .claude, state: .idle, project: "—", currentTask: "—", activeScript: nil, lastUpdated: Date()),
        AgentActivity(agent: .codex, state: .idle, project: "—", currentTask: "—", activeScript: nil, lastUpdated: Date()),
        AgentActivity(agent: .antigravity, state: .idle, project: "—", currentTask: "—", activeScript: nil, lastUpdated: Date())
    ]
    
    @Published private(set) var claudeLimits: LimitsSnapshot?
    @Published private(set) var claudeLimitsState: LimitsState = .estimated(reason: "not fetched yet")
    @Published private(set) var codexLimits: LimitsSnapshot?
    @Published private(set) var antigravityLimits: LimitsSnapshot?
    @Published private(set) var antigravityLimitsState: LimitsState = .estimated(reason: "not fetched yet")

    var snapshot: UsageSnapshot? {
        switch selectedAgent {
        case .claude:      return claudeSnapshot
        case .codex:       return codexSnapshot
        case .antigravity: return antigravitySnapshot
        }
    }

    var limits: LimitsSnapshot? {
        switch selectedAgent {
        case .claude:      return claudeLimits
        case .codex:       return codexLimits
        case .antigravity: return antigravityLimits
        }
    }

    var limitsState: LimitsState {
        switch selectedAgent {
        case .claude:      return claudeLimitsState
        case .codex:       return codexLimits != nil ? .live : .estimated(reason: "no Codex sessions found")
        case .antigravity: return antigravityLimitsState
        }
    }
    @Published private(set) var menuBarTitle: String = "--"
    @Published private(set) var menuBarUrgency: UsageStatus = .safe
    @Published var requestedTab: AppTab? = nil
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefreshAt: Date?
    @Published private(set) var settings: AppSettings

    private let dataSource = UsageDataSource()
    private let codexScanner = CodexScanner()
    private let antigravityScanner = AntigravityScanner()
    private let limitsProvider: LimitsProvider
    private let antigravityLimitsProvider: LimitsProvider
    private let notifier = Notifier()
    private let settingsManager = SettingsManager.shared
    private let claudeLimitsCacheURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".conductoragentwatch/claude-limits-cache.json")

    private var watcher: FileWatcher?
    private var lastClaudeEntriesCount: Int = 0
    private var fallbackTimer: Timer?
    private var limitsTimer: Timer?
    private var alternateTimer: Timer?
    private var alternateShowsCost = false

    private var usageTaskRunning = false
    private var limitsTaskRunning = false
    private var antigravityLimitsTaskRunning = false
    private var limitsBackoffUntil = Date.distantPast
    private var antigravityLimitsBackoffUntil = Date.distantPast

    /// Last two five-hour utilization readings, used for the slope-based
    /// "you'll hit the limit at HH:mm" prediction.
    private var fiveHourHistory: [(at: Date, utilization: Double)] = []
    
    private var lastActivityStates: [AIAgent: AgentActivityState] = [
        .claude: .idle,
        .codex: .idle,
        .antigravity: .idle
    ]

    init(
        limitsProvider: LimitsProvider = OAuthLimitsProvider(),
        antigravityLimitsProvider: LimitsProvider = AntigravityLimitsProvider()
    ) {
        self.limitsProvider = limitsProvider
        self.antigravityLimitsProvider = antigravityLimitsProvider
        self.settings = settingsManager.load()

        // Restore recent cached Claude live limits so a restart during a 429
        // still shows accurate live 5h/7d gauges immediately.
        if let cached = Self.loadCachedLimits(from: claudeLimitsCacheURL),
           Date().timeIntervalSince(cached.fetchedAt) < 30 * 60,
           !(cached.fiveHour?.isExpired() ?? false) {
            self.claudeLimits = cached
            self.claudeLimitsState = .live
        }
    }

    // MARK: - Lifecycle

    func start() {
        refreshUsage()
        refreshLimits(force: true)
        refreshAntigravityLimits(force: true)

        var watchPaths = UsageDataSource.discoverRoots().map(\.path)
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let codexPath = home.appendingPathComponent(".codex/sessions").path
        let agiPath = home.appendingPathComponent(".gemini/antigravity/brain").path
        
        if fm.fileExists(atPath: codexPath) {
            watchPaths.append(codexPath)
        }
        if fm.fileExists(atPath: agiPath) {
            watchPaths.append(agiPath)
        }

        if !watchPaths.isEmpty {
            let watcher = FileWatcher(paths: watchPaths, debounce: 3.0) { [weak self] in
                Task { @MainActor [weak self] in
                    self?.fileActivityDetected()
                }
            }
            watcher.start()
            self.watcher = watcher
        }
        rescheduleTimers()
    }

    func stop() {
        watcher?.stop()
        fallbackTimer?.invalidate()
        limitsTimer?.invalidate()
        alternateTimer?.invalidate()
    }

    private func rescheduleTimers() {
        fallbackTimer?.invalidate()
        let interval = TimeInterval(max(settings.refreshIntervalSeconds, 10))
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshUsage() }
        }

        limitsTimer?.invalidate()
        // Poll Antigravity every 2m (local agy CLI, zero rate-limit risk) and
        // Claude at most every 10m (respecting Anthropic's strict /api/oauth/usage limits).
        limitsTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshLimits()
                self?.refreshAntigravityLimits()
            }
        }

        alternateTimer?.invalidate()
        if settings.menuBarDisplayMode == .alternate {
            alternateTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.alternateShowsCost.toggle()
                    self.updateMenuBarTitle()
                }
            }
        }
    }

    private func fileActivityDetected() {
        refreshUsage()
        // Refresh Antigravity live limits via local `agy /usage` if older than 30s.
        if let fetched = antigravityLimits?.fetchedAt, Date().timeIntervalSince(fetched) > 30 {
            refreshAntigravityLimits()
        } else if antigravityLimits == nil {
            refreshAntigravityLimits()
        }
        // Note: Claude live limits are refreshed inside refreshUsage() ONLY when
        // Claude's own transcript entry count actually increased, preventing
        // Antigravity/Codex activity from triggering Claude 429 rate limits.
    }

    // MARK: - Refresh

    func refreshUsage() {
        guard !usageTaskRunning else { return }
        usageTaskRunning = true
        isRefreshing = true
        Task {
            let now = Date()
            // Phase 1: Run all three scans concurrently.
            // scan() caches the latest-modified file for each scanner.
            async let claudeScan  = dataSource.scan()
            async let codexScan   = codexScanner.scan()
            async let agiScan     = antigravityScanner.scan()
            
            let (snap, codexResult, agi) = await (claudeScan, codexScan, agiScan)
            
            // Phase 2: Activity checks MUST run after their scanner's scan()
            // because they now reuse the cached latest-file from scan().
            async let claudeAct   = dataSource.scanActivity(now: now)
            async let codexAct    = codexScanner.scanActivity(now: now)
            async let agiAct      = antigravityScanner.scanActivity(now: now)
            
            let (claudeActivity, codexActivity, agiActivity) = await (claudeAct, codexAct, agiAct)
            
            self.claudeSnapshot      = snap
            self.codexSnapshot       = codexResult.snapshot
            self.codexLimits         = codexResult.limits
            self.antigravitySnapshot = agi
            
            let claudeChanged = snap.totalEntries != self.lastClaudeEntriesCount && self.lastClaudeEntriesCount > 0
            self.lastClaudeEntriesCount = snap.totalEntries
            if claudeChanged {
                self.refreshLimits(minAge: 180)
            }
            
            let newActivities = [claudeActivity, codexActivity, agiActivity]
            self.activities = newActivities
            self.processActivityTransitions(newActivities: newActivities)
            
            self.lastRefreshAt = Date()
            self.usageTaskRunning = false
            self.isRefreshing = false
            self.didUpdate()
        }
    }

    private func processActivityTransitions(newActivities: [AgentActivity]) {
        for act in newActivities {
            let agent = act.agent
            let oldState = lastActivityStates[agent] ?? .idle
            let newState = act.state
            
            if oldState != newState {
                if oldState == .running && newState == .finished {
                    notifier.notifyTaskFinished(agent: agent, project: act.project, taskName: act.currentTask)
                } else if oldState == .running && newState == .interventionNeeded {
                    notifier.notifyInterventionNeeded(agent: agent, project: act.project, taskName: act.currentTask)
                }
                lastActivityStates[agent] = newState
            }
        }
    }

    func refreshLimits(force: Bool = false, minAge: TimeInterval = 10 * 60) {
        guard !limitsTaskRunning else { return }
        let now = Date()
        if !force {
            if now < limitsBackoffUntil { return }
            // Anthropic aggressively rate-limits /api/oauth/usage; keep background polls >= minAge apart.
            if let fetched = claudeLimits?.fetchedAt, now.timeIntervalSince(fetched) < minAge { return }
        }
        limitsTaskRunning = true
        Task {
            do {
                let snap = try await limitsProvider.fetch()
                self.claudeLimits = snap
                self.claudeLimitsState = .live
                self.limitsBackoffUntil = .distantPast
                Self.saveCachedLimits(snap, to: self.claudeLimitsCacheURL)
                if let fiveHour = snap.fiveHour {
                    self.fiveHourHistory.append((snap.fetchedAt, fiveHour.utilization))
                    if self.fiveHourHistory.count > 2 {
                        self.fiveHourHistory.removeFirst(self.fiveHourHistory.count - 2)
                    }
                }
            } catch let error as LimitsError {
                // Keep showing recently fetched live limits on transient 429 / network errors
                // instead of snapping the gauge and timer to a divergent local estimate.
                let hasFreshLiveCache: Bool = {
                    guard let cached = self.claudeLimits else { return false }
                    let age = Date().timeIntervalSince(cached.fetchedAt)
                    if age > 30 * 60 { return false }
                    if let resetsAt = cached.fiveHour?.resetsAt, resetsAt <= Date() { return false }
                    return true
                }()

                switch error {
                case .unauthorized:
                    self.claudeLimitsState = .estimated(reason: error.description)
                    self.limitsBackoffUntil = Date().addingTimeInterval(15 * 60)
                case .rateLimited(let retryAfter):
                    if !hasFreshLiveCache {
                        self.claudeLimitsState = .estimated(reason: error.description)
                    }
                    // Respect Retry-After but enforce at least a 10-minute cooldown (handles server Retry-After: 0 glitches).
                    let wait = max(10 * 60, retryAfter ?? 0)
                    self.limitsBackoffUntil = Date().addingTimeInterval(wait)
                case .noCredentials:
                    self.claudeLimitsState = .estimated(reason: error.description)
                    self.limitsBackoffUntil = Date().addingTimeInterval(10 * 60)
                default:
                    if !hasFreshLiveCache {
                        self.claudeLimitsState = .estimated(reason: error.description)
                    }
                    self.limitsBackoffUntil = Date().addingTimeInterval(5 * 60)
                }
            } catch {
                if self.claudeLimits == nil {
                    self.claudeLimitsState = .estimated(reason: error.localizedDescription)
                }
                self.limitsBackoffUntil = Date().addingTimeInterval(5 * 60)
            }
            self.limitsTaskRunning = false
            self.didUpdate()
        }
    }

    private static func saveCachedLimits(_ snapshot: LimitsSnapshot, to url: URL) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func loadCachedLimits(from url: URL) -> LimitsSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LimitsSnapshot.self, from: data)
    }

    func refreshAntigravityLimits(force: Bool = false) {
        guard !antigravityLimitsTaskRunning else { return }
        let now = Date()
        if !force {
            if now < antigravityLimitsBackoffUntil { return }
            if let fetched = antigravityLimits?.fetchedAt, now.timeIntervalSince(fetched) < 60 { return }
        }
        antigravityLimitsTaskRunning = true
        Task {
            do {
                let snap = try await antigravityLimitsProvider.fetch()
                self.antigravityLimits = snap
                self.antigravityLimitsState = .live
                self.antigravityLimitsBackoffUntil = .distantPast
            } catch {
                if self.antigravityLimits == nil {
                    self.antigravityLimitsState = .estimated(reason: error.localizedDescription)
                }
                self.antigravityLimitsBackoffUntil = Date().addingTimeInterval(5 * 60)
            }
            self.antigravityLimitsTaskRunning = false
            self.didUpdate()
        }
    }

    func manualRefresh() {
        ClaudeCredentials.resetNegativeCache()
        refreshUsage()
        refreshLimits(force: true)
        refreshAntigravityLimits(force: true)
    }

    private func didUpdate() {
        updateMenuBarTitle()
        if let (utilization, isLive) = fiveHourUtilization() {
            notifier.evaluate(agent: selectedAgent, utilizationPercent: utilization, isLive: isLive)
        }
    }

    // MARK: - Settings

    func updateSettings(_ newSettings: AppSettings) {
        guard newSettings != settings else { return }
        let needsTimerReschedule =
            newSettings.refreshIntervalSeconds != settings.refreshIntervalSeconds ||
            newSettings.menuBarDisplayMode != settings.menuBarDisplayMode
        settings = newSettings
        settingsManager.save(newSettings)
        if needsTimerReschedule {
            rescheduleTimers()
        }
        updateMenuBarTitle()
    }

    var settingsFilePath: String { settingsManager.settingsURL.path }

    // MARK: - Derived values

    /// Effective plan token limit for local estimation.
    var localTokenLimit: Int {
        settings.tokenLimit(for: selectedAgent, observedMaxBlockTokens: snapshot?.maxBlockTokens ?? 0)
    }

    /// Five-hour window utilization in percent for a specific agent: server-truth
    /// when available, otherwise estimated from the active block vs plan limit.
    func fiveHourUtilization(for agent: AIAgent, now: Date = Date()) -> (value: Double, isLive: Bool)? {
        let agentSnap: UsageSnapshot?
        let agentLimits: LimitsSnapshot?
        let isLive: Bool

        switch agent {
        case .claude:
            agentSnap = claudeSnapshot
            agentLimits = claudeLimits
            isLive = claudeLimitsState.isLive
        case .codex:
            agentSnap = codexSnapshot
            agentLimits = codexLimits
            isLive = codexLimits != nil
        case .antigravity:
            agentSnap = antigravitySnapshot
            agentLimits = antigravityLimits
            isLive = antigravityLimitsState.isLive
        }

        if isLive, let window = agentLimits?.fiveHour {
            return (window.effectiveUtilization(at: now), true)
        }
        guard let snap = agentSnap else { return nil }
        guard let block = snap.activeBlock else { return (0, false) }
        let limit = max(settings.tokenLimit(for: agent, observedMaxBlockTokens: snap.maxBlockTokens), 1)
        return (min(100, Double(block.totalTokens) / Double(limit) * 100), false)
    }

    /// Five-hour window utilization in percent for the selected agent.
    func fiveHourUtilization(now: Date = Date()) -> (value: Double, isLive: Bool)? {
        fiveHourUtilization(for: selectedAgent, now: now)
    }

    /// Local estimation gauge fallback when server data is missing.
    var estimatedFiveHourWindow: LimitWindow? {
        guard let snap = snapshot else { return nil }
        guard let block = snap.activeBlock else {
            return LimitWindow(key: "five_hour", label: "5-hour session", utilization: 0, resetsAt: nil)
        }
        let limit = max(localTokenLimit, 1)
        return LimitWindow(
            key: "five_hour",
            label: "5-hour session",
            utilization: min(100, Double(block.totalTokens) / Double(limit) * 100),
            resetsAt: block.endTime
        )
    }

    /// "At current pace you'll hit the session limit at HH:mm" when the
    /// projection crosses 100% before the window resets; otherwise an
    /// "on pace" message. Nil when there is no signal at all.
    var sessionPrediction: String? {
        let now = Date()

        // Preferred: slope of the last two server utilization readings (Claude only).
        if limitsState.isLive, let window = limits?.fiveHour, let resetsAt = window.resetsAt {
            if window.isExpired(at: now) {
                return "Session window reset"
            }
            if selectedAgent == .claude, fiveHourHistory.count == 2 {
                let (t0, u0) = fiveHourHistory[0]
                let (t1, u1) = fiveHourHistory[1]
                let minutes = t1.timeIntervalSince(t0) / 60
                if minutes > 0.5, u1 > u0 {
                    let slope = (u1 - u0) / minutes // % per minute
                    let minutesTo100 = (100 - window.utilization) / slope
                    let hitAt = now.addingTimeInterval(minutesTo100 * 60)
                    if hitAt < resetsAt {
                        return "At current pace you'll hit the session limit at \(Format.time(hitAt))"
                    }
                }
            }
            return window.utilization >= 100 ? "Session limit reached" : "On pace until reset"
        }

        // Fallback: local burn rate vs configured/auto-detected token limit.
        guard let block = snapshot?.activeBlock, let rate = block.burnRate,
              rate.tokensPerMinute > 0
        else { return nil }
        let limit = localTokenLimit
        let remainingTokens = Double(limit - block.totalTokens)
        if remainingTokens <= 0 { return "Estimated session limit reached" }
        let minutesToLimit = remainingTokens / rate.tokensPerMinute
        let hitAt = now.addingTimeInterval(minutesToLimit * 60)
        if hitAt < block.endTime {
            return "At current pace you'll hit the session limit at \(Format.time(hitAt)) (estimated)"
        }
        return "On pace until reset (estimated)"
    }

    // MARK: - Menu bar

    private func updateMenuBarTitle() {
        menuBarTitle = computeMenuBarTitle()
        if settings.menuBarShowAllAgents {
            let maxUtil = AIAgent.allCases
                .compactMap { fiveHourUtilization(for: $0)?.value }
                .max() ?? 0
            menuBarUrgency = UsageStatus(percentage: maxUtil)
        } else {
            let util = fiveHourUtilization()?.value ?? 0
            menuBarUrgency = UsageStatus(percentage: util)
        }
    }

    private func computeMenuBarTitle() -> String {
        if settings.menuBarShowAllAgents {
            let showCost = settings.menuBarDisplayMode == .cost ||
                (settings.menuBarDisplayMode == .alternate && alternateShowsCost)
            return AIAgent.allCases.map { agent in
                let metric = showCost ? costTitle(for: agent) : percentageTitle(for: agent)
                return "\(agent.abbreviation) \(metric)"
            }.joined(separator: " · ")
        }

        let metric: String
        switch settings.menuBarDisplayMode {
        case .percentage:
            metric = percentageTitle(for: selectedAgent)
        case .cost:
            metric = costTitle(for: selectedAgent)
        case .alternate:
            metric = alternateShowsCost ? costTitle(for: selectedAgent) : percentageTitle(for: selectedAgent)
        }
        return "\(selectedAgent.abbreviation): \(metric)"
    }

    private func percentageTitle(for agent: AIAgent) -> String {
        guard let (value, _) = fiveHourUtilization(for: agent) else { return "--" }
        let warning = value >= 90 ? " ⚠" : ""
        return "\(Int(value.rounded()))%\(warning)"
    }

    private func costTitle(for agent: AIAgent) -> String {
        let snap: UsageSnapshot?
        switch agent {
        case .claude:      snap = claudeSnapshot
        case .codex:       snap = codexSnapshot
        case .antigravity: snap = antigravitySnapshot
        }
        guard let snap else { return "--" }
        let cost: Double
        switch settings.menuBarCostSource {
        case .today: cost = snap.todayCost
        case .sessionWindow: cost = snap.activeBlock?.costUSD ?? 0
        }
        return String(format: "$%.2f", cost)
    }
}

// MARK: - UI-facing derived values
//
// Purely additive helpers consumed by the SwiftUI layer. The data layer above
// is the source of truth; these only reshape it for presentation.
extension UsageStore {
    /// Local token-usage percentage of the active block vs the plan limit.
    var localTokenPercentage: Double {
        guard let block = snapshot?.activeBlock else { return 0 }
        let limit = max(localTokenLimit, 1)
        return min(100, Double(block.totalTokens) / Double(limit) * 100)
    }

    var tokenStatus: UsageStatus { UsageStatus(percentage: localTokenPercentage) }

    /// Tokens used in the current active block (0 when idle).
    var activeBlockTokens: Int { snapshot?.activeBlock?.totalTokens ?? 0 }

    /// Tokens remaining in the active block before hitting the plan limit.
    var tokensRemaining: Int { max(0, localTokenLimit - activeBlockTokens) }

    /// Fraction (0...1) of the current 5-hour block that has elapsed.
    var sessionElapsedFraction: Double {
        guard let block = snapshot?.activeBlock else { return 0 }
        let elapsed = Date().timeIntervalSince(block.startTime)
        return min(1, max(0, elapsed / Aggregator.sessionDuration))
    }

    /// "Xh Ym left" for the active window (server resetsAt when live, otherwise local 5h block), or nil when idle.
    var sessionTimeLeft: String? {
        if limitsState.isLive, let resetsAt = limits?.fiveHour?.resetsAt {
            let remaining = resetsAt.timeIntervalSinceNow
            return remaining > 0 ? Format.duration(remaining) : "resetting…"
        }
        guard let block = snapshot?.activeBlock else { return nil }
        let remaining = block.endTime.timeIntervalSinceNow
        guard remaining > 0 else { return "resetting…" }
        return Format.duration(remaining)
    }

    /// Human label for the effective plan.
    var planDisplayName: String {
        switch settings.plan {
        case .auto:
            let limit = localTokenLimit
            if limit <= 7_000 { return "Pro" }
            if limit <= 35_000 { return "Max5" }
            if limit <= 140_000 { return "Max20" }
            return "Custom"
        case .pro: return "Pro"
        case .max5: return "Max5"
        case .max20: return "Max20"
        case .custom: return "Custom"
        }
    }

    /// Burn rate in tokens/hour for the active block (0 when idle).
    var burnRatePerHour: Int {
        guard let rate = snapshot?.activeBlock?.burnRate else { return 0 }
        return Int(rate.tokensPerMinute * 60)
    }

    /// Today's distinct model count.
    var todayModelCount: Int {
        guard let snap = snapshot else { return 0 }
        let key = Self.todayKeyFormatter.string(from: Date())
        return snap.daily.first { $0.dateKey == key }?.modelCosts.count ?? 0
    }

    /// This-week (last 7 days) totals from the daily rollup.
    var weekTotals: (cost: Double, tokens: Int) {
        guard let snap = snapshot else { return (0, 0) }
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        let recent = snap.daily.filter { $0.date >= cutoff }
        return (recent.reduce(0) { $0 + $1.cost }, recent.reduce(0) { $0 + $1.tokens.total })
    }

    /// Per-model usage for the dashboard "Model Usage" card. The retained snapshot
    /// does not keep raw entries, so this uses the 30-day model breakdown as the
    /// closest available distribution (today-only per-model tokens are not stored).
    var dashboardModelUsage: [ModelUsage] {
        Array((snapshot?.modelBreakdown ?? []).prefix(5))
    }

    private func makeSummary(for agent: AIAgent, from snap: UsageSnapshot?) -> AgentSnapshot {
        guard let s = snap else { return .empty(agent) }
        return AgentSnapshot(
            agent: agent,
            inputTokens: s.daily.reduce(0) { $0 + $1.tokens.input },
            outputTokens: s.daily.reduce(0) { $0 + $1.tokens.output },
            costUSD: s.daily.reduce(0) { $0 + $1.cost },
            sessionCount: s.blocks.count,
            lastActivity: s.blocks.last?.actualEndTime ?? s.generatedAt
        )
    }

    /// Returns the AgentSnapshot for the currently selected agent.
    var selectedAgentSnapshot: AgentSnapshot {
        switch selectedAgent {
        case .claude:      return claudeSummary
        case .codex:       return codexSummary
        case .antigravity: return antigravitySummary
        }
    }

    /// Summaries for the overview cards
    var claudeSummary: AgentSnapshot { makeSummary(for: .claude, from: claudeSnapshot) }
    var codexSummary: AgentSnapshot { makeSummary(for: .codex, from: codexSnapshot) }
    var antigravitySummary: AgentSnapshot { makeSummary(for: .antigravity, from: antigravitySnapshot) }

    private static let todayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}


