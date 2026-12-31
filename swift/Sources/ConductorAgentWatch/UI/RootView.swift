import Combine
import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case overview   = "Overview"
    case dashboard  = "Dashboard"
    case live       = "Live"
    case activity   = "Activity"
    case analytics  = "Analytics"
    case settings   = "Settings"

    static let primaryTabs: [AppTab] = [.overview, .dashboard, .live, .activity, .analytics]

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .overview:   return "square.grid.2x2"
        case .dashboard:  return "gauge.with.dots.needle.67percent"
        case .live:       return "waveform.path.ecg"
        case .activity:   return "bolt.horizontal.fill"
        case .analytics:  return "chart.xyaxis.line"
        case .settings:   return "gearshape"
        }
    }

    var shortcutKey: KeyEquivalent? {
        switch self {
        case .overview:  return "1"
        case .dashboard: return "2"
        case .live:      return "3"
        case .activity:  return "4"
        case .analytics: return "5"
        case .settings:  return ","
        }
    }
}

/// Widget root: warm background + header + contextual agent bar + 5-tab bar + content.
struct RootView: View {
    @EnvironmentObject private var store: UsageStore
    @State private var selectedTab: AppTab = .overview
    @State private var previousTab: AppTab = .overview
    @State private var hoverQuit = false
    @State private var now = Date()

    private let clock = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var showsAgentPicker: Bool {
        selectedTab != .overview && selectedTab != .activity
    }

    private var hasInterventionNeeded: Bool {
        store.activities.contains { $0.state == .interventionNeeded }
    }

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 10) {
                header
                if showsAgentPicker {
                    agentPicker
                }
                tabBar
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(14)
        }
        .frame(minWidth: 400, minHeight: 400)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1.5)
        )
        .preferredColorScheme(.dark)
        .onReceive(clock) { now = $0 }
        .onReceive(store.$requestedTab.compactMap { $0 }) { tab in
            selectedTab = tab
            store.requestedTab = nil
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            AppIconImage(size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("Conductor AgentWatch")
                    .font(.firaCode(15, weight: .bold))
                    .foregroundStyle(showsAgentPicker ? AnyShapeStyle(store.selectedAgent.textGradient) : AnyShapeStyle(Color.neutral100))
                    .lineLimit(1)
                Text("Track API usage")
                    .font(.firaCode(10))
                    .foregroundStyle(Color.neutral400)
            }
            Spacer(minLength: 4)

            // Data freshness chip
            HStack(spacing: 5) {
                Circle()
                    .fill(store.isRefreshing ? Color.warnFrom : Color.safeFrom)
                    .frame(width: 6, height: 6)
                Text(freshnessLabel)
                    .font(.firaCode(10, weight: .medium))
                    .foregroundStyle(store.isRefreshing ? Color.warnFrom : Color.neutral300)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .help(store.lastRefreshAt.map { "Last refreshed at \(Format.time($0))" } ?? "Waiting for first refresh")

            // Refresh (⌘R)
            iconButton(system: "arrow.clockwise", spinning: store.isRefreshing, active: false) {
                store.manualRefresh()
            }
            .keyboardShortcut("r", modifiers: .command)
            .help("Refresh usage data and limits (⌘R)")

            // Settings gear (⌘,)
            iconButton(system: "gearshape", spinning: false, active: selectedTab == .settings) {
                if selectedTab == .settings {
                    selectedTab = previousTab
                } else {
                    previousTab = selectedTab
                    selectedTab = .settings
                }
            }
            .keyboardShortcut(",", modifiers: .command)
            .help("Settings (⌘,)")

            // Close Widget Window (X)
            Button {
                if let window = NSApp.windows.first(where: { $0 is WidgetWindow }) {
                    window.orderOut(nil)
                }
                var s = store.settings
                if s.showDesktopWidget {
                    s.showDesktopWidget = false
                    store.updateSettings(s)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(hoverQuit ? Color.critFrom : Color.neutral400)
                    .frame(width: 28, height: 28)
                    .background(
                        (hoverQuit ? Color.critFrom.opacity(0.12) : Color.clear),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
            }
            .buttonStyle(.plain)
            .onHover { hoverQuit = $0 }
            .help("Hide Widget")
        }
        .background(WindowDragArea())
    }

    // MARK: - Contextual Agent Picker

    private var agentPicker: some View {
        HStack(spacing: 6) {
            ForEach(AIAgent.allCases) { agent in
                agentTab(agent)
            }
        }
        .padding(4)
        .background(Color.neutral900.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.neutral800, lineWidth: 1))
    }

    private func agentTab(_ agent: AIAgent) -> some View {
        let active = store.selectedAgent == agent
        let accent = Color(hex: agent.accentHex)
        return Button { store.selectedAgent = agent } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(active ? Color.white : accent)
                    .frame(width: 6, height: 6)
                Text(agent.rawValue)
                    .font(.firaCode(11, weight: active ? .semibold : .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .foregroundStyle(active ? .white : Color.neutral400)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(
                            colors: [accent.opacity(0.9), accent.opacity(0.55)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                        .shadow(color: accent.opacity(0.5), radius: 6, y: 2)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 5-Tab Bar

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(AppTab.primaryTabs) { tab in
                let active = selectedTab == tab
                let showBadge = tab == .activity && hasInterventionNeeded
                tabButton(tab: tab, active: active, showBadge: showBadge)
            }
        }
        .padding(4)
        .background(Color.neutral900.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10).stroke(Color.neutral800, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func tabButton(tab: AppTab, active: Bool, showBadge: Bool) -> some View {
        let button = Button {
            selectedTab = tab
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 11, weight: .medium))
                Text(tab.rawValue)
                    .font(.firaCode(11, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                if showBadge {
                    Circle()
                        .fill(Color.warnFrom)
                        .frame(width: 6, height: 6)
                        .shadow(color: Color.warnFrom.opacity(0.8), radius: 3)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .foregroundStyle(active ? Color.white : Color.neutral400)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(showsAgentPicker ? store.selectedAgent.activeGradient : LinearGradient(
                            colors: [Color(hex: 0x0284C7), Color(hex: 0x2563EB)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                        .shadow(color: (showsAgentPicker ? store.selectedAgent.primaryColor : Color(hex: 0x2563EB)).opacity(0.4), radius: 6, y: 2)
                }
            }
        }
        .buttonStyle(.plain)

        if let key = tab.shortcutKey {
            button.keyboardShortcut(key, modifiers: .command)
        } else {
            button
        }
    }

    @ViewBuilder
    private var content: some View {
        switch selectedTab {
        case .overview:
            OverviewView { agent in
                store.selectedAgent = agent
                selectedTab = .dashboard
            }
        case .dashboard:
            DashboardView()
                .id("dashboard-\(store.selectedAgent.id)")
        case .live:
            LiveView()
                .id("live-\(store.selectedAgent.id)")
        case .activity:
            ActivityView()
        case .analytics:
            AnalyticsView()
                .id("analytics-\(store.selectedAgent.id)")
        case .settings:
            SettingsView()
                .id("settings-\(store.selectedAgent.id)")
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func iconButton(system: String, spinning: Bool, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if spinning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: system)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(active ? Color.white : Color.neutral300)
                }
            }
            .frame(width: 28, height: 28)
            .background(
                active ? store.selectedAgent.primaryColor.opacity(0.85) : Color.white.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 8)
            )
        }
        .buttonStyle(.plain)
    }

    private var freshnessLabel: String {
        if store.isRefreshing { return "Syncing…" }
        guard let refreshed = store.lastRefreshAt else { return "—" }
        let elapsed = max(0, Int(now.timeIntervalSince(refreshed)))
        if elapsed < 5 { return "just now" }
        if elapsed < 60 { return "\(elapsed)s ago" }
        let mins = elapsed / 60
        if mins < 60 { return "\(mins)m ago" }
        return "\(mins / 60)h ago"
    }
}

/// Transparent AppKit view that initiates native window dragging on mouseDown,
/// making the custom header reliably draggable on macOS even inside an NSPanel.
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView { DragNSView() }
    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
