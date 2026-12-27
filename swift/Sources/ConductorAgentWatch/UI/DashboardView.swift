import Combine
import SwiftUI

/// Unified Dashboard tab: merged Hero + Limit Headroom rings at top,
/// compact above-the-fold 2×2 summary grid, and 30-day model distribution below.
struct DashboardView: View {
    @EnvironmentObject private var store: UsageStore
    @State private var now = Date()
    private let clock = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if store.snapshot == nil {
                loading
            } else if let snap = store.snapshot, snap.totalEntries == 0 && !store.limitsState.isLive {
                EmptyStateView()
            } else {
                dashboardContent
            }
        }
    }

    // MARK: - Loading

    private var loading: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text("Scanning \(store.selectedAgent.rawValue) usage data…")
                .font(.firaCode(12))
                .foregroundStyle(Color.neutral400)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Dashboard Content

    private var dashboardContent: some View {
        ScrollView {
            VStack(spacing: 14) {
                heroQuotaCard
                statGrid
                modelUsageCard
            }
            .padding(.bottom, 8)
        }
        .onReceive(clock) { now = $0 }
    }

    // MARK: - Merged Hero + Limit Headroom Card

    private var agentPlanLabel: String {
        switch store.selectedAgent {
        case .claude:      return store.planDisplayName
        case .codex:       return "ChatGPT / Codex"
        case .antigravity: return "Google AI Pro"
        }
    }

    private var weeklyUtilization: (value: Double, subtitle: String, isLive: Bool) {
        if store.limitsState.isLive, let sevenDay = store.limits?.sevenDay {
            let sub: String
            if let resetsAt = sevenDay.resetsAt {
                let remaining = resetsAt.timeIntervalSince(now)
                sub = remaining > 0 ? "resets in \(Format.duration(remaining))" : "resetting…"
            } else {
                sub = "7-day live"
            }
            return (sevenDay.effectiveUtilization(at: now), sub, true)
        }

        // Local 7-day fallback estimate
        let totals = store.weekTotals
        let weeklyLimit = max(store.localTokenLimit, 1) * 7
        let pct = min(100.0, Double(totals.tokens) / Double(weeklyLimit) * 100.0)
        return (pct, "7d est.", false)
    }

    private var heroQuotaCard: some View {
        let sessionResult = store.fiveHourUtilization(now: now) ?? (value: 0.0, isLive: false)
        let sessionSub: String = {
            if store.limitsState.isLive, let resetsAt = store.limits?.fiveHour?.resetsAt {
                let remaining = resetsAt.timeIntervalSince(now)
                return remaining > 0 ? "resets in \(Format.duration(remaining))" : "resetting…"
            }
            if let block = store.snapshot?.activeBlock {
                let remaining = block.endTime.timeIntervalSince(now)
                return remaining > 0 ? "\(Format.duration(remaining)) left" : "resetting…"
            }
            return "no active session"
        }()
        let weekly = weeklyUtilization

        return VStack(alignment: .leading, spacing: 14) {
            // Header + LIVE/EST pill
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(store.selectedAgent.rawValue) · \(agentPlanLabel)")
                        .font(.firaCode(15, weight: .bold))
                        .foregroundStyle(store.selectedAgent.textGradient)
                    Text("Active 5h block & 7d quota")
                        .font(.firaCode(10))
                        .foregroundStyle(Color.neutral400)
                }
                Spacer()
                ThemedPill(
                    text: store.limitsState.isLive ? "LIVE API" : "ESTIMATED",
                    color: store.limitsState.isLive ? .safeFrom : store.selectedAgent.primaryColor
                )
            }

            // Side-by-side 5h Session, 7d Weekly, and optional 3rd-party / model-specific ring
            let hasThirdRing = store.limitsState.isLive && store.limits?.modelSpecificWeekly != nil
            let ringDiameter: CGFloat = hasThirdRing ? 94 : 112
            HStack(spacing: hasThirdRing ? 8 : 12) {
                compactRing(
                    percentage: sessionResult.value,
                    gradient: sessionResult.isLive ? UsageStatus(percentage: sessionResult.value).gradient : store.selectedAgent.ringGradient,
                    label: "5h Session",
                    subtitle: sessionSub,
                    diameter: ringDiameter
                )
                .help("5-hour rate limit utilization (server-truth when live, otherwise estimated vs \(Format.tokens(store.localTokenLimit)) token limit).")

                compactRing(
                    percentage: weekly.value,
                    gradient: weekly.isLive
                        ? UsageStatus(percentage: weekly.value).gradient
                        : LinearGradient(colors: [Color(hex: 0xA855F7), Color(hex: 0x6366F1)], startPoint: .leading, endPoint: .trailing),
                    label: weekly.isLive ? "7d Weekly" : "7d Est.",
                    subtitle: weekly.subtitle,
                    diameter: ringDiameter
                )
                .help("7-day quota utilization across all models.")

                if store.limitsState.isLive, let modelWeekly = store.limits?.modelSpecificWeekly {
                    let sub = modelWeekly.resetsAt.flatMap { $0.timeIntervalSince(now) > 0 ? "in \(Format.duration($0.timeIntervalSince(now)))" : nil } ?? "7d pool"
                    compactRing(
                        percentage: modelWeekly.effectiveUtilization(at: now),
                        gradient: UsageStatus(percentage: modelWeekly.effectiveUtilization(at: now)).gradient,
                        label: modelWeekly.label,
                        subtitle: sub,
                        diameter: ringDiameter
                    )
                }
            }
            .frame(maxWidth: .infinity)

            // Integrated pacing & active block burn strip
            if let prediction = store.sessionPrediction {
                let warns = prediction.contains("hit") || prediction.contains("reached")
                HStack(spacing: 8) {
                    Image(systemName: warns ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(warns ? Color.warnFrom : Color.safeFrom)
                    Text(prediction)
                        .font(.firaCode(10))
                        .foregroundStyle(Color.neutral300)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if let rate = store.snapshot?.activeBlock?.burnRate, rate.tokensPerMinute > 0 {
                        Text("\(Format.tokens(Int(rate.tokensPerMinute)))/m")
                            .font(.firaCode(10, weight: .semibold))
                            .foregroundStyle(Color.neutral400)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.neutral800.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }

            if case .estimated(let reason) = store.limitsState {
                let hint = (store.selectedAgent == .claude && reason.contains("401"))
                    ? "Live limits unavailable (401) — run `claude /login` in terminal, then Refresh."
                    : "Live limits unavailable: \(reason)"
                Text(hint)
                    .font(.firaCode(10))
                    .foregroundStyle(store.selectedAgent == .claude && reason.contains("401") ? Color.warnFrom : store.selectedAgent.primaryColor)
            }
        }
        .warmCard(padding: 16)
    }

    private func compactRing(
        percentage: Double,
        gradient: LinearGradient,
        label: String,
        subtitle: String,
        diameter: CGFloat = 112
    ) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.10), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: min(max(percentage, 0), 100) / 100)
                    .stroke(gradient, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 1) {
                    Text("\(Int(percentage.rounded()))%")
                        .font(.firaCode(diameter < 100 ? 19 : 22, weight: .bold))
                        .foregroundStyle(Color.neutral100)
                    Text(label)
                        .font(.firaCode(9, weight: .medium))
                        .foregroundStyle(Color.neutral400)
                        .lineLimit(1)
                }
            }
            .frame(width: diameter, height: diameter)

            Text(subtitle)
                .font(.firaCode(10))
                .foregroundStyle(Color.neutral400)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Compact 2x2 Summary Grid (Above the Fold)

    private var statGrid: some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            todayCard
            burnRateCard
            thisWeekCard
            topModelCard
        }
    }

    private var todayCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            cardHeader(
                tile: GradientIconTile(systemName: "chart.line.uptrend.xyaxis",
                                       colors: GradientIconTile.today, size: 32),
                title: "Today", subtitle: "\(store.todayModelCount) model\(store.todayModelCount == 1 ? "" : "s")"
            )
            VStack(spacing: 5) {
                StatRow(label: "Cost", value: Format.cost(store.snapshot?.todayCost ?? 0))
                StatRow(label: "Tokens", value: Format.tokens(store.snapshot?.todayTokens ?? 0))
                StatRow(label: "5h Block", value: Format.tokens(store.activeBlockTokens))
            }
        }
        .warmCard(padding: 14)
    }

    private var burnRateCard: some View {
        let rate = store.burnRatePerHour
        let limit = max(store.localTokenLimit, 1)
        let pctPerHour = Double(rate) / Double(limit) * 100.0
        let badge: (String, Color) = pctPerHour >= 30
            ? ("High Usage", .critFrom)
            : pctPerHour >= 15 ? ("Moderate Usage", .warnFrom) : ("Normal Usage", .safeFrom)
        return VStack(alignment: .leading, spacing: 8) {
            cardHeader(
                tile: GradientIconTile(systemName: "flame", colors: GradientIconTile.burnRate, size: 32),
                title: Format.tokens(rate), subtitle: "Tokens / Hour"
            )
            VStack(spacing: 6) {
                StatRow(label: "Window",
                        value: store.sessionTimeLeft.map { "\($0) left" } ?? "Idle")
                Text(badge.0)
                    .font(.firaCode(10, weight: .semibold))
                    .foregroundStyle(badge.1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(badge.1.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .warmCard(padding: 14)
    }

    private var thisWeekCard: some View {
        let totals = store.weekTotals
        return VStack(alignment: .leading, spacing: 8) {
            cardHeader(
                tile: GradientIconTile(systemName: "calendar", colors: GradientIconTile.week, size: 32),
                title: "This Week", subtitle: "7-Day Summary"
            )
            VStack(spacing: 5) {
                StatRow(label: "Cost", value: Format.cost(totals.cost))
                StatRow(label: "Tokens", value: Format.tokens(totals.tokens))
                StatRow(label: "Avg / Day", value: Format.cost(totals.cost / 7))
            }
        }
        .warmCard(padding: 14)
    }

    private var topModelCard: some View {
        let models = store.dashboardModelUsage
        let total = max(1, models.reduce(0) { $0 + $1.tokens.total })
        let top = models.first
        let topPct = top.map { Double($0.tokens.total) / Double(total) * 100.0 } ?? 0
        let projectedCost = store.snapshot?.activeBlock?.projection(now: Date()).map { Format.cost($0.projectedCost) } ?? "—"

        return VStack(alignment: .leading, spacing: 8) {
            cardHeader(
                tile: GradientIconTile(systemName: "cpu", colors: GradientIconTile.fiveHour, size: 32),
                title: "Top Model", subtitle: "30-Day Share"
            )
            VStack(spacing: 5) {
                StatRow(label: "Model", value: top.map { Format.shortModelName($0.model) } ?? "—")
                StatRow(label: "Share", value: top != nil ? String(format: "%.0f%%", topPct) : "—")
                StatRow(label: "Block Proj.", value: projectedCost)
            }
        }
        .warmCard(padding: 14)
    }

    private func cardHeader(tile: GradientIconTile, title: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            tile
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.firaCode(13, weight: .bold))
                    .foregroundStyle(Color.neutral100)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.firaCode(10))
                    .foregroundStyle(Color.neutral400)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Model usage (30 days)

    private var modelUsageCard: some View {
        let models = store.dashboardModelUsage
        let total = max(1, models.reduce(0) { $0 + $1.tokens.total })
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Model Usage")
                    .font(.firaCode(13, weight: .bold))
                    .foregroundStyle(Color.neutral100)
                Text("Distribution by model (30 days)")
                    .font(.firaCode(10))
                    .foregroundStyle(Color.neutral400)
            }
            if models.isEmpty {
                Text("No model usage data available")
                    .font(.firaCode(11))
                    .foregroundStyle(Color.neutral500)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
                    modelRow(model, total: total, index: index)
                }
            }
        }
        .warmCard()
    }

    private func modelRow(_ model: ModelUsage, total: Int, index: Int) -> some View {
        let pct = Double(model.tokens.total) / Double(total) * 100
        let dotColors: [Color] = [Color(hex: 0xA855F7), Color(hex: 0x3B82F6), Color(hex: 0x22C55E)]
        let dot = dotColors[min(index, dotColors.count - 1)]
        return HStack(spacing: 12) {
            Circle().fill(dot).frame(width: 10, height: 10)
            VStack(spacing: 4) {
                HStack {
                    Text(Format.shortModelName(model.model))
                        .font(.firaCode(11, weight: .medium))
                        .foregroundStyle(Color.neutral100)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Format.tokens(model.tokens.total)) (\(String(format: "%.1f", pct))%)")
                        .font(.firaCode(10))
                        .foregroundStyle(Color.neutral400)
                }
                ThemedProgressBar(
                    value: pct / 100,
                    tint: LinearGradient(colors: [dot, dot.opacity(0.6)],
                                         startPoint: .leading, endPoint: .trailing),
                    height: 5
                )
            }
        }
    }
}
