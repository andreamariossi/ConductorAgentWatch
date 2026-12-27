import Combine
import SwiftUI

/// Overview tab — three compact terminal-style cards, one per agent.
/// Clicking any card drills straight into that agent's Dashboard.
struct OverviewView: View {
    @EnvironmentObject private var store: UsageStore
    var onSelectAgent: ((AIAgent) -> Void)? = nil

    enum FooterScope: String {
        case today = "Today"
        case all   = "All time"
    }

    @State private var footerScope: FooterScope = .today
    @State private var now = Date()
    private let clock = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                scopeBar
                AgentCompactCard(agent: .claude, footerScope: footerScope, now: now, onTap: { onSelectAgent?(.claude) })
                AgentCompactCard(agent: .codex, footerScope: footerScope, now: now, onTap: { onSelectAgent?(.codex) })
                AgentCompactCard(agent: .antigravity, footerScope: footerScope, now: now, onTap: { onSelectAgent?(.antigravity) })
            }
            .padding(.bottom, 8)
        }
        .onReceive(clock) { now = $0 }
    }

    private var scopeBar: some View {
        HStack {
            Text("All agents · click a card to inspect")
                .font(.firaCode(10))
                .foregroundStyle(Color.neutral500)
            Spacer()
            Button {
                footerScope = (footerScope == .today) ? .all : .today
            } label: {
                HStack(spacing: 4) {
                    Text("Footer:")
                        .foregroundStyle(Color.neutral400)
                    Text(footerScope.rawValue)
                        .foregroundStyle(Color(hex: 0x38BDF8))
                        .fontWeight(.semibold)
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.neutral400)
                }
                .font(.firaCode(10))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("Toggle card footer totals between Today and All scanned history")
        }
        .padding(.horizontal, 2)
    }
}

// MARK: - Compact agent card

struct AgentCompactCard: View {
    let agent: AIAgent
    let footerScope: OverviewView.FooterScope
    let now: Date
    var onTap: (() -> Void)? = nil

    @EnvironmentObject private var store: UsageStore
    @State private var isHovered = false

    // MARK: - Computed data

    private var agentSnap: AgentSnapshot {
        switch agent {
        case .claude:      return store.claudeSummary
        case .codex:       return store.codexSummary
        case .antigravity: return store.antigravitySummary
        }
    }

    private var agentSnapshot: UsageSnapshot? {
        switch agent {
        case .claude:      return store.claudeSnapshot
        case .codex:       return store.codexSnapshot
        case .antigravity: return store.antigravitySnapshot
        }
    }

    private var needsIntervention: Bool {
        store.activities.first(where: { $0.agent == agent })?.state == .interventionNeeded
    }

    private var sourceBadge: (text: String, color: Color) {
        switch agent {
        case .claude:
            switch store.claudeLimitsState {
            case .live:
                return ("LIVE", .safeFrom)
            case .estimated(let reason):
                if reason.contains("401") {
                    return ("LOGIN", .warnFrom)
                }
                return ("EST", Color(hex: 0x38BDF8))
            }
        case .codex:
            return store.codexLimits != nil ? ("LIVE", .safeFrom) : ("EST", Color(hex: 0x38BDF8))
        case .antigravity:
            return store.antigravityLimitsState.isLive ? ("LIVE", .safeFrom) : ("EST", Color(hex: 0x38BDF8))
        }
    }

    // Session progress (0…1) and label
    private var sessionFraction: Double {
        switch agent {
        case .claude:
            if store.claudeLimitsState.isLive, let window = store.claudeLimits?.fiveHour {
                return min(1.0, max(0.0, window.effectiveUtilization(at: now) / 100.0))
            }
        case .codex:
            if let window = store.codexLimits?.fiveHour {
                return min(1.0, max(0.0, window.effectiveUtilization(at: now) / 100.0))
            }
        case .antigravity:
            if store.antigravityLimitsState.isLive, let window = store.antigravityLimits?.fiveHour {
                return min(1.0, max(0.0, window.effectiveUtilization(at: now) / 100.0))
            }
        }

        guard let s = agentSnapshot, let block = s.activeBlock else { return 0 }
        let limit = store.settings.tokenLimit(for: agent, observedMaxBlockTokens: s.maxBlockTokens)
        return min(1.0, Double(block.totalTokens) / Double(max(limit, 1)))
    }

    private var sessionTimeLabel: String {
        switch agent {
        case .claude:
            if store.claudeLimitsState.isLive, let window = store.claudeLimits?.fiveHour, let resetsAt = window.resetsAt {
                let remaining = resetsAt.timeIntervalSince(now)
                return remaining > 0 ? "resets in \(Format.duration(remaining))" : "resetting…"
            }
        case .codex:
            if let window = store.codexLimits?.fiveHour, let resetsAt = window.resetsAt {
                let remaining = resetsAt.timeIntervalSince(now)
                return remaining > 0 ? "resets in \(Format.duration(remaining))" : "resetting…"
            }
        case .antigravity:
            if store.antigravityLimitsState.isLive, let window = store.antigravityLimits?.fiveHour, let resetsAt = window.resetsAt {
                let remaining = resetsAt.timeIntervalSince(now)
                return remaining > 0 ? "resets in \(Format.duration(remaining))" : "resetting…"
            }
        }

        guard let s = agentSnapshot else { return "—" }
        if let block = s.activeBlock {
            let remaining = block.endTime.timeIntervalSince(now)
            if remaining > 0 { return "ends in \(Format.duration(remaining))" }
            return "resetting…"
        }
        return "\(s.blocks.count) sessions"
    }

    private var sessionPct: Int {
        Int((sessionFraction * 100).rounded())
    }

    // Weekly progress (0…1) and label
    private var weeklyFraction: Double {
        switch agent {
        case .claude:
            if store.claudeLimitsState.isLive, let window = store.claudeLimits?.sevenDay {
                return min(1.0, max(0.0, window.effectiveUtilization(at: now) / 100.0))
            }
        case .codex:
            if let window = store.codexLimits?.sevenDay {
                return min(1.0, max(0.0, window.effectiveUtilization(at: now) / 100.0))
            }
        case .antigravity:
            if store.antigravityLimitsState.isLive, let window = store.antigravityLimits?.sevenDay {
                return min(1.0, max(0.0, window.effectiveUtilization(at: now) / 100.0))
            }
        }

        guard let s = agentSnapshot else { return 0 }
        let limit = store.settings.tokenLimit(for: agent, observedMaxBlockTokens: s.maxBlockTokens)
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        let recent = s.daily.filter { $0.date >= cutoff }
        let weeklyTokens = recent.reduce(0) { $0 + $1.tokens.total }
        return min(1.0, Double(weeklyTokens) / Double(max(limit, 1) * 7))
    }

    private var weeklyLabel: String {
        var resetPrefix: String? = nil
        switch agent {
        case .claude:
            if store.claudeLimitsState.isLive, let resetsAt = store.claudeLimits?.sevenDay?.resetsAt {
                let remaining = resetsAt.timeIntervalSince(now)
                if remaining > 0 { resetPrefix = "resets in \(Format.duration(remaining))" }
            }
        case .codex:
            if let resetsAt = store.codexLimits?.sevenDay?.resetsAt {
                let remaining = resetsAt.timeIntervalSince(now)
                if remaining > 0 { resetPrefix = "resets in \(Format.duration(remaining))" }
            }
        case .antigravity:
            if store.antigravityLimitsState.isLive, let resetsAt = store.antigravityLimits?.sevenDay?.resetsAt {
                let remaining = resetsAt.timeIntervalSince(now)
                if remaining > 0 { resetPrefix = "resets in \(Format.duration(remaining))" }
            }
        }

        guard let s = agentSnapshot else { return resetPrefix ?? "—" }
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        let recent = s.daily.filter { $0.date >= cutoff }
        let weeklyCost = Format.cost(recent.reduce(0) { $0 + $1.cost })
        if let resetPrefix {
            return "\(resetPrefix) · \(weeklyCost)"
        }
        return weeklyCost
    }

    private var weeklyPct: Int {
        Int((weeklyFraction * 100).rounded())
    }

    private var burnRateLabel: String {
        guard let s = agentSnapshot, let block = s.activeBlock, let rate = block.burnRate else { return "—" }
        let tpm = rate.tokensPerMinute
        return tpm > 0 ? "\(Format.tokens(Int(tpm)))" : "—"
    }

    private var isLive: Bool {
        agentSnapshot?.activeBlock != nil
    }

    // Footer stats (Today vs All time)
    private var todayDaily: DailyUsage? {
        guard let s = agentSnapshot else { return nil }
        let cal = Calendar.current
        return s.daily.first { cal.isDateInToday($0.date) }
    }

    private var footerStats: (input: String, output: String, cost: String, turns: Int) {
        switch footerScope {
        case .today:
            let inTok = todayDaily?.tokens.input ?? 0
            let outTok = todayDaily?.tokens.output ?? 0
            let cost = agentSnapshot?.todayCost ?? 0
            let cal = Calendar.current
            let turns = agentSnapshot?.blocks
                .filter { cal.isDateInToday($0.actualEndTime) || cal.isDateInToday($0.startTime) }
                .reduce(0) { $0 + $1.entryCount } ?? 0
            return (Format.tokens(inTok), Format.tokens(outTok), Format.cost(cost), turns)
        case .all:
            let turns = agentSnapshot?.blocks.reduce(0) { $0 + $1.entryCount } ?? 0
            return (
                Format.tokens(agentSnap.inputTokens),
                Format.tokens(agentSnap.outputTokens),
                Format.cost(agentSnap.costUSD),
                turns
            )
        }
    }

    private var costPerTurn: String {
        guard let s = agentSnapshot, let block = s.activeBlock, block.entryCount > 0 else { return "—" }
        return Format.cost(block.costUSD / Double(block.entryCount))
    }

    // MARK: - Accent colour

    private var accent: Color { Color(hex: agent.accentHex) }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerRow
            Divider().background(Color.neutral700.opacity(0.5))
            progressRow(label: "Session",
                        timeLabel: sessionTimeLabel,
                        pct: sessionPct,
                        fraction: sessionFraction,
                        barColor: agent.sessionColor)
            .help(agent == .antigravity
                  ? "Session: Estimated from your local Antigravity conversation history."
                  : "Session: 5-hour rate limit utilization (server-truth when LIVE, otherwise estimated from your local active block vs plan limit).")
            progressRow(label: "Weekly",
                        timeLabel: weeklyLabel,
                        pct: weeklyPct,
                        fraction: weeklyFraction,
                        barColor: agent.weeklyColor)
            .help("Weekly: 7-day rate limit utilization and accumulated cost over the last 7 days.")
            Divider().background(Color.neutral700.opacity(0.5))
            statsRow
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(hex: 0x0D1117).opacity(isHovered ? 0.98 : 0.92))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(accent.opacity(isHovered ? 0.55 : 0.22), lineWidth: isHovered ? 1.5 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: accent.opacity(isHovered ? 0.22 : 0.12), radius: isHovered ? 12 : 10, x: 0, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            onTap?()
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }

    // MARK: - Header row

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 8) {
            // Agent name pill
            Text(agentDisplayName)
                .font(.firaCode(15, weight: .bold))
                .foregroundStyle(accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 5))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(accent.opacity(0.35), lineWidth: 1)
                )

            // Source trust pill (LIVE / EST / LOGIN)
            let badge = sourceBadge
            Text(badge.text)
                .font(.firaCode(9, weight: .bold))
                .foregroundStyle(badge.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(badge.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(badge.color.opacity(0.3), lineWidth: 1)
                )

            // Inline intervention pill when waiting for user approval
            if needsIntervention {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.warnFrom)
                        .frame(width: 6, height: 6)
                    Text("Needs Input")
                        .font(.firaCode(9, weight: .semibold))
                        .foregroundStyle(Color.warnFrom)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.warnFrom.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.warnFrom.opacity(0.35), lineWidth: 1)
                )
            }

            Spacer(minLength: 4)

            // Activity dot + burn rate + drill-down chevron
            HStack(spacing: 5) {
                Circle()
                    .fill(isLive ? Color.safeFrom : Color.neutral600)
                    .frame(width: 6, height: 6)
                    .shadow(color: isLive ? Color.safeFrom.opacity(0.8) : .clear, radius: 3)
                if burnRateLabel != "—" {
                    Text("\(burnRateLabel)/m")
                        .font(.firaCode(10))
                        .foregroundStyle(Color.neutral300)
                } else {
                    Text(isLive ? "ACTIVE" : "IDLE")
                        .font(.firaCode(10, weight: .medium))
                        .foregroundStyle(isLive ? Color.safeFrom : Color.neutral500)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHovered ? accent : Color.neutral600)
            }
        }
    }

    private var agentDisplayName: String {
        switch agent {
        case .claude:      return "CLAUDE"
        case .codex:       return "CODEX"
        case .antigravity: return "ANTIGRAVITY"
        }
    }

    // MARK: - Progress row

    private func progressRow(
        label: String, timeLabel: String,
        pct: Int, fraction: Double,
        barColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.firaCode(12, weight: .semibold))
                    .foregroundStyle(Color.neutral100)
                Spacer()
                Text(timeLabel)
                    .font(.firaCode(10))
                    .foregroundStyle(Color.neutral400)
                    .lineLimit(1)
                Text("\(pct)%")
                    .font(.firaCode(12, weight: .bold))
                    .foregroundStyle(Color.neutral100)
                    .frame(width: 36, alignment: .trailing)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.neutral800.opacity(0.7))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [barColor, barColor.opacity(0.65)],
                                startPoint: .leading, endPoint: .trailing
                            )
                        )
                        .frame(width: max(0, min(1, fraction)) * geo.size.width)
                }
            }
            .frame(height: 7)
        }
    }

    // MARK: - Stats row

    private var statsRow: some View {
        let stats = footerStats
        return HStack(spacing: 0) {
            Text(footerScope == .today ? "TODAY:" : "ALL:")
                .font(.firaCode(9, weight: .bold))
                .foregroundStyle(Color.neutral500)
                .padding(.trailing, 5)

            statChip(icon: "↓", value: stats.input, iconColor: Color(hex: 0x6FA8DC))
            Text("·").font(.firaCode(11)).foregroundStyle(Color.neutral600).padding(.horizontal, 4)
            statChip(icon: "↑", value: stats.output, iconColor: Color(hex: 0xA855F7))
            Text("·").font(.firaCode(11)).foregroundStyle(Color.neutral600).padding(.horizontal, 4)

            Text(stats.cost)
                .font(.firaCode(11, weight: .medium))
                .foregroundStyle(Color(hex: 0xF8A55A))

            if footerScope == .today && costPerTurn != "—" {
                Text("·").font(.firaCode(11)).foregroundStyle(Color.neutral600).padding(.horizontal, 4)
                Text("\(costPerTurn)/t")
                    .font(.firaCode(10))
                    .foregroundStyle(Color.neutral500)
            }

            Spacer()

            Text("\(stats.turns)")
                .font(.firaCode(11, weight: .semibold))
                .foregroundStyle(Color.neutral300)
            Text("turns")
                .font(.firaCode(10))
                .foregroundStyle(Color.neutral600)
                .padding(.leading, 3)
        }
    }

    private func statChip(icon: String, value: String, iconColor: Color) -> some View {
        HStack(spacing: 3) {
            Text(icon)
                .font(.firaCode(10, weight: .bold))
                .foregroundStyle(iconColor)
            Text(value)
                .font(.firaCode(11))
                .foregroundStyle(Color.neutral300)
        }
    }
}
