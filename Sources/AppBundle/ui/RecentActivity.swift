import AppKit
import SwiftUI

@MainActor
final class RecentActivity: ObservableObject {
    static let shared = RecentActivity()
    struct Entry: Identifiable {
        let id = UUID()
        let time = Date()
        let app: String
        let workspace: String
        let current: String
        let pulled: Bool
        weak var window: Window?
    }
    @Published private(set) var entries: [Entry] = []

    func record(_ window: Window, from: String, current: String, pulled: Bool) {
        entries.removeAll { $0.window === window && $0.pulled == pulled }
        entries.insert(Entry(app: window.app.name ?? "An app", workspace: from, current: current, pulled: pulled, window: window), at: 0)
        entries = Array(entries.prefix(30))
    }

    func dismiss(_ entry: Entry) {
        if let window = entry.window, !entry.pulled, Window.get(byId: window.windowId) === window {
            focusAttention.clear(windowId: window.windowId)
            updateTrayText()
        }
        entries.removeAll { $0.id == entry.id }
    }

    func clear() { entries = [] }
}

@MainActor
func runWindowMenuAction(_ action: @escaping @MainActor (CmdIo) -> Bool) {
    guard let token: RunSessionGuard = .isServerEnabled else { return }
    Task {
        await withErrorReporting("Managing a window", userMessage: "Airlock could not complete the window action.") {
            try await runLightSession(.menuBarButton, token) {
                let io = CmdIo(stdin: .emptyStdin)
                if !action(io) {
                    MessageModel.shared.message = Message(type: .notice, description: "Window Action Unavailable", body: io.stderr.joined(separator: "\n"))
                }
            }
        }
    }
}

@MainActor
private let activityPanel = AgentWindow(
    contentRect: NSRect(x: 0, y: 0, width: 490, height: 400),
    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false,
)

@MainActor
func showRecentActivity() {
    if !activityPanel.isVisible {
        activityPanel.title = "Recent Activity"
        activityPanel.isReleasedWhenClosed = false
        activityPanel.minSize = NSSize(width: 460, height: 260)
        activityPanel.contentView = NSHostingView(rootView: RecentActivityView())
        activityPanel.center()
    }
    NSApp.activate(ignoringOtherApps: true)
    activityPanel.makeKeyAndOrderFront(nil)
}

private struct RecentActivityView: View {
    @ObservedObject var history = RecentActivity.shared
    @ObservedObject var tray = TrayMenuModel.shared

    var body: some View {
        VStack(spacing: 0) {
            if history.entries.isEmpty {
                ContentUnavailableView("No recent requests", systemImage: "rectangle.on.rectangle",
                                       description: Text("Blocked requests and automatic window moves will appear here."))
            } else {
                List(history.entries) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.app).font(.headline)
                            Spacer()
                            Text(entry.time, style: .time).foregroundStyle(.secondary)
                        }
                        Text(entry.pulled
                            ? "Moved from \(entry.workspace) to \(entry.current) after a launch key."
                            : "Requested focus on \(entry.workspace). Airlock kept focus on \(entry.current).")
                        HStack {
                            Button(entry.pulled ? "Go to Window" : "Go There") { select(entry, bring: false) }
                            Button("Bring Here") { select(entry, bring: true) }
                            Spacer()
                            Button("Dismiss") { history.dismiss(entry) }
                        }.buttonStyle(.borderless).disabled(!tray.isEnabled)
                    }.padding(.vertical, 6)
                }
            }
            Divider()
            HStack {
                Text("Last 30 requests in this session").foregroundStyle(.secondary)
                Spacer()
                Button("Clear History") { history.clear() }.disabled(history.entries.isEmpty)
            }.padding()
        }
    }

    private func select(_ entry: RecentActivity.Entry, bring: Bool) {
        activityPanel.orderOut(nil)
        runWindowMenuAction { io in
            guard let window = entry.window, window.isBound, Window.get(byId: window.windowId) === window,
                  window.layoutReason == .standard else { return io.err("This window is no longer available") }
            if bring { return summonAppWindow(window, to: focus.workspace, io: io) }
            guard let workspace = window.nodeWorkspace, checkWorkspaceCanBeFocused(workspace, io) else { return false }
            return window.focusWindow()
        }
    }
}
