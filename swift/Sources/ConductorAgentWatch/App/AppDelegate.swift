import AppKit
import Combine
import SwiftUI

/// AppKit shell: status item with live usage text, floating desktop widget window,
/// and context menu on right-click. Runs as an accessory app (no Dock icon).
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static var retainedDelegate: AppDelegate?

    static func main() {
        if CommandLine.arguments.contains("--diagnose") {
            Diagnose.run()
            exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var widgetWindow: WidgetWindow?
    private var store: UsageStore?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let fontCount = FiraCode.registerFonts()
        FileHandle.standardError.write(
            Data("[ConductorAgentWatch] Registered \(fontCount) Fira Code font face(s)\n".utf8)
        )

        let store = UsageStore()
        self.store = store

        // Create status bar item
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem = statusItem
        if let button = statusItem.button {
            button.title = "--"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            
            // Set the app icon in the status bar button
            if let url = Bundle.module.url(forResource: "AppIcon", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                image.size = NSSize(width: 16, height: 16)
                image.isTemplate = true
                button.image = image
                button.imagePosition = .imageLeft
            }
        }

        // Initialize the AgentBar-inspired menu bar popover
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                onOpenWidget: { [weak self] agent, tab in
                    self?.openWidget(agent: agent, tab: tab)
                },
                onQuit: { [weak self] in
                    self?.quit()
                }
            ).environmentObject(store)
        )
        self.popover = popover

        // Initialize and show the widget window on launch
        let widgetWindow = WidgetWindow(store: store)
        self.widgetWindow = widgetWindow
        if store.settings.showDesktopWidget {
            widgetWindow.orderFrontRegardless()
        }

        // Bind menu bar title and color-coded urgency updates
        Publishers.CombineLatest(store.$menuBarTitle, store.$menuBarUrgency)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] title, urgency in
                self?.applyStatusItem(title: title, urgency: urgency)
            }
            .store(in: &cancellables)

        store.start()
    }

    private func applyStatusItem(title: String, urgency: UsageStatus) {
        guard let button = statusItem?.button else { return }
        switch urgency {
        case .safe:
            button.contentTintColor = nil
            button.attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                ]
            )
        case .warning:
            button.contentTintColor = .systemOrange
            button.attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .foregroundColor: NSColor.systemOrange,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
                ]
            )
        case .critical:
            button.contentTintColor = .systemRed
            button.attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .foregroundColor: NSColor.systemRed,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .bold)
                ]
            )
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.stop()
    }

    // MARK: - Status item interactions

    @objc private func statusItemClicked(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            popover?.performClose(nil)
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func openWidget(agent: AIAgent?, tab: AppTab?) {
        popover?.performClose(nil)
        if let agent {
            store?.selectedAgent = agent
        }
        if let tab {
            store?.requestedTab = tab
        }
        guard let widgetWindow else { return }
        NSApp.activate(ignoringOtherApps: true)
        widgetWindow.makeKeyAndOrderFront(nil)
        if let store = store, !store.settings.showDesktopWidget {
            var s = store.settings
            s.showDesktopWidget = true
            store.updateSettings(s)
        }
    }

    private func toggleWidget() {
        guard let widgetWindow else { return }
        let makeVisible = !widgetWindow.isVisible
        if makeVisible {
            NSApp.activate(ignoringOtherApps: true)
            widgetWindow.makeKeyAndOrderFront(nil)
        } else {
            widgetWindow.orderOut(nil)
        }
        if let store = store {
            var s = store.settings
            s.showDesktopWidget = makeVisible
            store.updateSettings(s)
        }
    }

    func updateWidgetVisibility() {
        guard let widgetWindow, let store = store else { return }
        if store.settings.showDesktopWidget {
            widgetWindow.orderFrontRegardless()
        } else {
            widgetWindow.orderOut(nil)
        }
    }

    private func showContextMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()

        let widgetTitle = (widgetWindow?.isVisible == true) ? "Hide Widget" : "Show Widget"
        let toggleItem = NSMenuItem(title: widgetTitle, action: #selector(toggleWidgetFromMenu), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        for agent in AIAgent.allCases {
            let item = NSMenuItem(title: agent.rawValue, action: #selector(selectAgentFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = agent.rawValue
            item.state = (store?.selectedAgent == agent) ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "Refresh", action: #selector(refresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Conductor AgentWatch", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        // Temporarily attach the menu so it pops up, then detach
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func toggleWidgetFromMenu() {
        toggleWidget()
    }

    @objc private func selectAgentFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let agent = AIAgent(rawValue: raw) else { return }
        store?.selectedAgent = agent
    }

    @objc private func refresh() {
        store?.manualRefresh()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
