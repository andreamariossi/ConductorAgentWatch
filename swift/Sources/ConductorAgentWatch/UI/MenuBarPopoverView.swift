import Combine
import SwiftUI

/// Sleek, AgentBar-inspired menu bar popover anchored to the status bar icon.
/// Shows all 3 agents at a glance with 5h/7d bars, reset countdowns, and one-click
/// drill-down into the full desktop widget.
struct MenuBarPopoverView: View {
    @EnvironmentObject private var store: UsageStore
    var onOpenWidget: (AIAgent?, AppTab?) -> Void
    var onQuit: () -> Void

    @State private var now = Date()
    @State private var hoveredAgent: AIAgent? = nil
    private let clock = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().background(Color.white.opacity(0.08))

            VStack(spacing: 12) {
                agentSection(.claude)
                agentSection(.codex)
                agentSection(.antigravity)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider().background(Color.white.opacity(0.08))
            footer
        }
        .frame(width: 340)
        .background(Color(hex: 0x111215))
        .preferredColorScheme(.dark)
        .onAppear { now = Date() }
        .onReceive(clock) { now = $0 }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            AppIconImage(size: 18)
            Text("Conductor AgentWatch")
                .font(.firaCode(13, weight: .bold))
                .foregroundStyle(Color.neutral100)

            Spacer()

            Button {
                store.manualRefresh()
            } label: {
                Group {
                    if store.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.neutral400)
                    }
                }
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Refresh all agents")

            Button {
                onOpenWidget(nil, .overview)
            } label: {
                Image(systemName: "macwindow")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.neutral400)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open full desktop widget")

            Button {
                onOpenWidget(nil, .settings)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.neutral400)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Per-Agent Section

    private func agentSection(_ agent: AIAgent) -> some View {
        let accent = Color(hex: agent.accentHex)
        let fiveHour = fiveHourData(for: agent)
        let sevenDay = sevenDayData(for: agent)
        let isHovered = hoveredAgent == agent
        let isLive = isLiveSource(for: agent)

        return VStack(alignment: .leading, spacing: 6) {
            // Top row: dot + Name + Plan + compact horizontal bar
            HStack(spacing: 8) {
                Circle()
                    .fill(accent)
                    .frame(width: 8, height: 8)

                Text(displayTitle(for: agent))
                    .font(.firaCode(12, weight: .bold))
                    .foregroundStyle(Color.neutral100)

                Text(planTag(for: agent))
                    .font(.firaCode(10))
                    .foregroundStyle(Color.neutral500)

                if !isLive {
                    Text("EST")
                        .font(.firaCode(8, weight: .bold))
                        .foregroundStyle(Color(hex: 0x38BDF8))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color(hex: 0x38BDF8).opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
                }

                Spacer(minLength: 8)

                // Compact status bar (AgentBar signature element)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.white.opacity(0.10))
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(accent)
                            .frame(width: max(fiveHour.pct > 0 ? 4 : 0, min(1, fiveHour.pct / 100.0) * geo.size.width))
                    }
                }
                .frame(width: 68, height: 8)
            }

            // 5h row
            metricRow(
                period: "5h",
                primary: fiveHour.primary,
                resetText: fiveHour.reset,
                pct: fiveHour.pct
            )

            // 7d row
            metricRow(
                period: "7d",
                primary: sevenDay.primary,
                resetText: sevenDay.reset,
                pct: sevenDay.pct
            )

            // Optional 3P pool row for Antigravity (Claude/GPT)
            if agent == .antigravity,
               store.antigravityLimitsState.isLive,
               let thirdParty = store.antigravityLimits?.modelSpecificWeekly {
                let pct = thirdParty.effectiveUtilization(at: now)
                let reset = thirdParty.resetsAt.flatMap { $0.timeIntervalSince(now) > 0 ? Format.duration($0.timeIntervalSince(now)) : nil }
                metricRow(
                    period: "3P",
                    primary: "Claude/GPT",
                    resetText: reset,
                    pct: pct
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? Color.white.opacity(0.05) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            hoveredAgent = hovering ? agent : (hoveredAgent == agent ? nil : hoveredAgent)
        }
        .onTapGesture {
            onOpenWidget(agent, .dashboard)
        }
    }

    private func metricRow(period: String, primary: String, resetText: String?, pct: Double) -> some View {
        HStack(spacing: 0) {
            Text(period)
                .font(.firaCode(11))
                .foregroundStyle(Color.neutral500)
                .frame(width: 30, alignment: .leading)

            Text(primary)
                .font(.firaCode(11, weight: .medium))
                .foregroundStyle(Color.neutral200)
                .lineLimit(1)

            Spacer(minLength: 6)

            if let resetText {
                HStack(spacing: 4) {
                    Text(resetText)
                        .font(.firaCode(10))
                        .foregroundStyle(Color.neutral500)
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color.neutral500)
                }
                .padding(.trailing, 10)
            }

            Text("\(Int(pct.rounded()))%")
                .font(.firaCode(11, weight: .semibold))
                .foregroundStyle(pctColor(pct))
                .frame(width: 34, alignment: .trailing)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Last updated: \(freshnessText)")
                    .font(.firaCode(10))
                    .foregroundStyle(Color.neutral400)
                Text("Click any agent for full dashboard")
                    .font(.firaCode(9))
                    .foregroundStyle(Color.neutral600)
            }

            Spacer()

            Button("Quit") {
                onQuit()
            }
            .buttonStyle(.plain)
            .font(.firaCode(11, weight: .medium))
            .foregroundStyle(Color.neutral400)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Data Helpers

    private func displayTitle(for agent: AIAgent) -> String {
        switch agent {
        case .claude:      return "Claude Code"
        case .codex:       return "OpenAI Codex"
        case .antigravity: return "Antigravity"
        }
    }

    private func planTag(for agent: AIAgent) -> String {
        switch agent {
        case .claude:      return store.planDisplayName
        case .codex:       return "ChatGPT"
        case .antigravity: return "AI Pro"
        }
    }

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

    private func fiveHourData(for agent: AIAgent) -> (primary: String, reset: String?, pct: Double) {
        let pct = store.fiveHourUtilization(for: agent, now: now)?.value ?? 0
        let snap = snapshot(for: agent)
        let activeTok = snap?.activeBlock?.totalTokens ?? 0

        let reset: String?
        if let w = limits(for: agent)?.fiveHour, let r = w.resetsAt, r.timeIntervalSince(now) > 0 {
            reset = Format.duration(r.timeIntervalSince(now))
        } else if let block = snap?.activeBlock, block.endTime.timeIntervalSince(now) > 0 {
            reset = Format.duration(block.endTime.timeIntervalSince(now))
        } else {
            reset = nil
        }

        let primary = activeTok > 0 ? "\(Format.tokens(activeTok)) tok" : "\(Int(pct.rounded()))%"
        return (primary, reset, pct)
    }

    private func sevenDayData(for agent: AIAgent) -> (primary: String, reset: String?, pct: Double) {
        let snap = snapshot(for: agent)
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
        let recent = snap?.daily.filter { $0.date >= cutoff } ?? []
        let weekTokens = recent.reduce(0) { $0 + $1.tokens.total }
        let weekCost = recent.reduce(0) { $0 + $1.cost }

        let pct: Double
        let reset: String?
        if let w = limits(for: agent)?.sevenDay {
            pct = w.effectiveUtilization(at: now)
            reset = w.resetsAt.flatMap { $0.timeIntervalSince(now) > 0 ? Format.duration($0.timeIntervalSince(now)) : nil }
        } else {
            let limit = store.settings.tokenLimit(for: agent, observedMaxBlockTokens: snap?.maxBlockTokens ?? 0)
            pct = min(100, Double(weekTokens) / Double(max(limit, 1) * 7) * 100)
            reset = nil
        }

        let primary = weekCost > 0 ? Format.cost(weekCost) : "\(Int(pct.rounded()))%"
        return (primary, reset, pct)
    }

    private func pctColor(_ pct: Double) -> Color {
        switch pct {
        case 90...: return .critFrom
        case 70..<90: return .warnFrom
        default: return .neutral100
        }
    }

    private var freshnessText: String {
        if store.isRefreshing { return "syncing…" }
        guard let refreshed = store.lastRefreshAt else { return "—" }
        let elapsed = max(0, Int(now.timeIntervalSince(refreshed)))
        if elapsed < 10 { return "just now" }
        if elapsed < 60 { return "\(elapsed)s ago" }
        let mins = elapsed / 60
        if mins < 60 { return "\(mins)m ago" }
        return "\(mins / 60)h ago"
    }
}

private extension Color {
    static let neutral200 = Color(hex: 0xE7E5E4)
}
