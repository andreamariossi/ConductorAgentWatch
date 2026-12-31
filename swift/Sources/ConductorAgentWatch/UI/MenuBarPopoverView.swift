import Combine
import SwiftUI

/// Compact menu bar popover in Conductor AgentWatch's own warm-dark visual language:
/// combined Today spend strip, per-agent mini-cards with circular 5h rings,
/// inline 7d progress capsules, live burn/intervention badges, and quick actions.
struct MenuBarPopoverView: View {
    @EnvironmentObject private var store: UsageStore
    var onOpenWidget: (AIAgent?, AppTab?) -> Void
    var onQuit: () -> Void

    @State private var now = Date()
    @State private var hoveredAgent: AIAgent? = nil
    private let clock = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    private var combinedTodayCost: Double {
        (store.claudeSnapshot?.todayCost ?? 0) +
        (store.codexSnapshot?.todayCost ?? 0) +
        (store.antigravitySnapshot?.todayCost ?? 0)
    }

    private var activeAgentCount: Int {
        [store.claudeSnapshot, store.codexSnapshot, store.antigravitySnapshot]
            .filter { $0?.activeBlock != nil }
            .count
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.neutral900, Color(hex: 0x0B0E14)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(alignment: .leading, spacing: 10) {
                header
                summaryStrip

                VStack(spacing: 8) {
                    agentCard(.claude)
                    agentCard(.codex)
                    agentCard(.antigravity)
                }

                footer
            }
            .padding(14)
        }
        .frame(width: 356)
        .preferredColorScheme(.dark)
        .onAppear { now = Date() }
        .onReceive(clock) { now = $0 }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            AppIconImage(size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text("Conductor AgentWatch")
                    .font(.firaCode(12, weight: .bold))
                    .foregroundStyle(Color.neutral100)
                Text(freshnessText)
                    .font(.firaCode(9))
                    .foregroundStyle(store.isRefreshing ? Color.warnFrom : Color.neutral400)
            }

            Spacer()

            headerIconButton(system: "arrow.clockwise", spinning: store.isRefreshing, help: "Refresh all agents") {
                store.manualRefresh()
            }
            headerIconButton(system: "gearshape", spinning: false, help: "Settings") {
                onOpenWidget(nil, .settings)
            }
        }
    }

    private func headerIconButton(system: String, spinning: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if spinning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: system)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.neutral300)
                }
            }
            .frame(width: 26, height: 26)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Combined Today Summary Strip

    private var summaryStrip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(activeAgentCount > 0 ? Color.safeFrom : Color.neutral600)
                    .frame(width: 6, height: 6)
                Text(activeAgentCount > 0 ? "\(activeAgentCount) active" : "All idle")
                    .font(.firaCode(10, weight: .medium))
                    .foregroundStyle(activeAgentCount > 0 ? Color.safeFrom : Color.neutral400)
            }

            Spacer()

            HStack(spacing: 4) {
                Text("TODAY")
                    .font(.firaCode(9, weight: .bold))
                    .foregroundStyle(Color.neutral500)
                Text(Format.cost(combinedTodayCost))
                    .font(.firaCode(11, weight: .bold))
                    .foregroundStyle(Color(hex: 0xF8A55A))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
        )
    }

    // MARK: - Conductor Mini-Card (Circular 5h Ring + Weekly Capsule + Cost)

    private func agentCard(_ agent: AIAgent) -> some View {
        let accent = Color(hex: agent.accentHex)
        let fiveHour = fiveHourInfo(for: agent)
        let sevenDay = sevenDayInfo(for: agent)
        let isHovered = hoveredAgent == agent
        let isLive = isLiveSource(for: agent)
        let needsInput = store.activities.first(where: { $0.agent == agent })?.state == .interventionNeeded
        let todayCost = snapshot(for: agent)?.todayCost ?? 0

        return HStack(spacing: 11) {
            // Conductor's signature mini circular 5h ring
            miniRing(pct: fiveHour.pct, accent: accent)

            VStack(alignment: .leading, spacing: 5) {
                // Name + source pill + optional Needs Input
                HStack(spacing: 6) {
                    Text(agent.rawValue)
                        .font(.firaCode(12, weight: .bold))
                        .foregroundStyle(Color.neutral100)

                    Text(isLive ? "LIVE" : "EST")
                        .font(.firaCode(8, weight: .bold))
                        .foregroundStyle(isLive ? Color.safeFrom : Color(hex: 0x38BDF8))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            (isLive ? Color.safeFrom : Color(hex: 0x38BDF8)).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 3)
                        )

                    if needsInput {
                        Text("INPUT")
                            .font(.firaCode(8, weight: .bold))
                            .foregroundStyle(Color.warnFrom)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.warnFrom.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
                    }

                    Spacer(minLength: 4)

                    Text(Format.cost(todayCost))
                        .font(.firaCode(10, weight: .semibold))
                        .foregroundStyle(todayCost > 0 ? Color(hex: 0xF8A55A) : Color.neutral500)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(isHovered ? accent : Color.neutral600)
                }

                // 5h timing + burn rate line
                HStack(spacing: 6) {
                    Text(fiveHour.subtitle)
                        .font(.firaCode(9))
                        .foregroundStyle(Color.neutral400)
                        .lineLimit(1)

                    if let burn = burnRateText(for: agent) {
                        Text("·")
                            .foregroundStyle(Color.neutral600)
                        Text(burn)
                            .font(.firaCode(9))
                            .foregroundStyle(Color.neutral300)
                            .lineLimit(1)
                    }
                }

                // Compact 7d weekly capsule bar
                HStack(spacing: 6) {
                    Text("7d")
                        .font(.firaCode(9, weight: .semibold))
                        .foregroundStyle(Color.neutral500)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [accent, accent.opacity(0.55)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(sevenDay.pct > 0 ? 4 : 0, min(1, sevenDay.pct / 100.0) * geo.size.width))
                        }
                    }
                    .frame(height: 5)

                    Text("\(Int(sevenDay.pct.rounded()))%")
                        .font(.firaCode(9, weight: .bold))
                        .foregroundStyle(pctColor(sevenDay.pct))
                        .frame(width: 28, alignment: .trailing)

                    if let reset = sevenDay.reset {
                        Text(reset)
                            .font(.firaCode(9))
                            .foregroundStyle(Color.neutral500)
                            .lineLimit(1)
                    }
                }

                // Antigravity 3P pool pill (when live)
                if agent == .antigravity,
                   store.antigravityLimitsState.isLive,
                   let thirdParty = store.antigravityLimits?.modelSpecificWeekly {
                    let pct3p = Int(thirdParty.effectiveUtilization(at: now).rounded())
                    Text("Claude/GPT pool: \(pct3p)% used")
                        .font(.firaCode(9))
                        .foregroundStyle(Color.neutral500)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(hex: 0x0D1117).opacity(isHovered ? 0.98 : 0.88))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(accent.opacity(isHovered ? 0.55 : 0.20), lineWidth: isHovered ? 1.2 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hoveredAgent = hovering ? agent : (hoveredAgent == agent ? nil : hoveredAgent)
            }
        }
        .onTapGesture {
            onOpenWidget(agent, .dashboard)
        }
    }

    private func miniRing(pct: Double, accent: Color) -> some View {
        let ringColor: Color = pct >= 90 ? .critFrom : (pct >= 70 ? .warnFrom : accent)
        return ZStack {
            Circle()
                .stroke(Color.white.opacity(0.09), lineWidth: 4)
            Circle()
                .trim(from: 0, to: min(max(pct, 0), 100) / 100)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int(pct.rounded()))%")
                .font(.firaCode(10, weight: .bold))
                .foregroundStyle(Color.neutral100)
        }
        .frame(width: 40, height: 40)
    }

    // MARK: - Footer Quick Actions

    private var footer: some View {
        HStack(spacing: 6) {
            Button {
                onOpenWidget(nil, .overview)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Open Widget")
                        .font(.firaCode(10, weight: .semibold))
                }
                .foregroundStyle(Color.neutral100)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)

            Button {
                var s = store.settings
                s.menuBarShowAllAgents.toggle()
                store.updateSettings(s)
            } label: {
                Text(store.settings.menuBarShowAllAgents ? "Bar: All" : "Bar: 1")
                    .font(.firaCode(10, weight: .medium))
                    .foregroundStyle(store.settings.menuBarShowAllAgents ? Color.safeFrom : Color.neutral400)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("Toggle menu bar between single agent and all agents (CL · CX · AG)")

            Spacer()

            Button("Quit") {
                onQuit()
            }
            .buttonStyle(.plain)
            .font(.firaCode(10, weight: .medium))
            .foregroundStyle(Color.neutral400)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        }
        .padding(.top, 2)
    }

    // MARK: - Data Helpers

    private func isLiveSource(for agent: AIAgent) -> Bool {
        switch agent {
        case .claude:      return store.claudeLimitsState.isLive
        case .codex:       return store.codexLimits != nil
        case .antigravity: return store.antigravityLimitsState.isLive
        }
    }

    private func snapshot(for agent: AIAgent) -> UsageSnapshot? {
        switch agent {
        case .claude:      return store.claudeSnapshot
        case .codex:       return store.codexSnapshot
        case .antigravity: return store.antigravitySnapshot
        }
    }

    private func limits(for agent: AIAgent) -> LimitsSnapshot? {
        switch agent {
        case .claude:      return store.claudeLimitsState.isLive ? store.claudeLimits : nil
        case .codex:       return store.codexLimits
        case .antigravity: return store.antigravityLimitsState.isLive ? store.antigravityLimits : nil
        }
    }

    private func fiveHourInfo(for agent: AIAgent) -> (pct: Double, subtitle: String) {
        let pct = store.fiveHourUtilization(for: agent, now: now)?.value ?? 0
        if let w = limits(for: agent)?.fiveHour, let r = w.resetsAt {
            let rem = r.timeIntervalSince(now)
            return (pct, rem > 0 ? "5h resets in \(Format.duration(rem))" : "5h resetting…")
        }
        if let block = snapshot(for: agent)?.activeBlock {
            let rem = block.endTime.timeIntervalSince(now)
            return (pct, rem > 0 ? "5h ends in \(Format.duration(rem))" : "5h resetting…")
        }
        return (pct, "5h idle")
    }

    private func sevenDayInfo(for agent: AIAgent) -> (pct: Double, reset: String?) {
        let snap = snapshot(for: agent)
        if let w = limits(for: agent)?.sevenDay {
            let pct = w.effectiveUtilization(at: now)
            let reset = w.resetsAt.flatMap { $0.timeIntervalSince(now) > 0 ? Format.duration($0.timeIntervalSince(now)) : nil }
            return (pct, reset)
        }
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
        let weekTokens = (snap?.daily.filter { $0.date >= cutoff } ?? []).reduce(0) { $0 + $1.tokens.total }
        let limit = store.settings.tokenLimit(for: agent, observedMaxBlockTokens: snap?.maxBlockTokens ?? 0)
        let pct = min(100, Double(weekTokens) / Double(max(limit, 1) * 7) * 100)
        return (pct, nil)
    }

    private func burnRateText(for agent: AIAgent) -> String? {
        guard let rate = snapshot(for: agent)?.activeBlock?.burnRate, rate.tokensPerMinute > 0 else {
            return nil
        }
        return "\(Format.tokens(Int(rate.tokensPerMinute)))/m"
    }

    private func pctColor(_ pct: Double) -> Color {
        switch pct {
        case 90...: return .critFrom
        case 70..<90: return .warnFrom
        default: return .neutral300
        }
    }

    private var freshnessText: String {
        if store.isRefreshing { return "Syncing…" }
        guard let refreshed = store.lastRefreshAt else { return "Starting…" }
        let elapsed = max(0, Int(now.timeIntervalSince(refreshed)))
        if elapsed < 10 { return "Updated just now" }
        if elapsed < 60 { return "Updated \(elapsed)s ago" }
        let mins = elapsed / 60
        if mins < 60 { return "Updated \(mins)m ago" }
        return "Updated \(mins / 60)h ago"
    }
}
