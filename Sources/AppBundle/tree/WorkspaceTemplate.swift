import AppKit
import Common

/// Slot numbers, never live window IDs or project paths, identify the windows in a template.
struct WorkspaceTemplate: Codable, Equatable, Identifiable {
    var id: String { name }
    let name: String
    let slots: [Slot]
    let tiling: SavedContainer

    struct Slot: Codable, Equatable {
        let bundle: String
        var opensFolder = false
        var floating = false
        var position: CGPoint?
        var size: CGSize?
    }

    static func coding(editor: String, browser: String) -> Self {
        let slots = [Slot(bundle: editor, opensFolder: true), Slot(bundle: "com.apple.Terminal", opensFolder: true), Slot(bundle: browser)]
        let side = SavedContainer(children: [.window(.init(id: 1, pid: 0)), .window(.init(id: 2, pid: 0))],
                                  layout: .tiles, orientation: .v, weight: 2)
        return Self(name: "Coding project", slots: slots,
                    tiling: SavedContainer(children: [.window(.init(id: 0, pid: 0, weight: 3)), .container(side)],
                                           layout: .tiles, orientation: .h, weight: 1))
    }

    @MainActor
    static func capture(_ workspace: Workspace, name: String) -> Self? {
        var slots: [Slot] = []
        let tree = SavedContainer(workspace.rootTilingContainer).mapWindows { saved in
            guard let window = Window.get(byId: saved.id), let bundle = window.app.rawAppBundleId else { return nil }
            slots.append(Slot(bundle: bundle))
            return SavedWindow(id: UInt32(slots.count - 1), pid: 0, weight: saved.weight)
        }
        for window in workspace.floatingWindows {
            guard let bundle = window.app.rawAppBundleId else { continue }
            slots.append(Slot(bundle: bundle, floating: true, position: checkpointPosition(window),
                              size: window.lastFloatingFrame?.size ?? window.lastFloatingSize))
        }
        guard !slots.isEmpty else { return nil }
        return Self(name: name, slots: slots, tiling: tree)
    }

    @MainActor
    func arrange(_ windows: [Int: Window], in workspace: Workspace) {
        var live: [Int: Window] = [:]
        for (index, window) in windows {
            guard slots.indices.contains(index), window.isBound, window.nodeWorkspace === workspace,
                  window.layoutReason == .standard, window.app.rawAppBundleId == slots[index].bundle else { continue }
            let slot = slots[index]
            if slot.floating {
                window.bindAsFloatingWindow(to: workspace)
                if let size = slot.size {
                    window.lastFloatingSize = size
                    window.setAxFrame(nil, size)
                }
                if let point = slot.position { window.restoreUnhiddenProportionalPosition(point) }
            } else {
                window.bind(to: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
                live[index] = window
            }
        }
        let tree = tiling.mapWindows { slot in
            guard let window = live[Int(slot.id)] else { return nil }
            return SavedWindow(id: window.windowId, pid: window.app.pid, weight: slot.weight)
        }
        restoreTilingTree(tree, in: workspace)
        if let first = windows[0], first.nodeWorkspace === workspace { _ = first.focusWindow() }
    }
}

extension SavedContainer {
    func mapWindows(_ transform: (SavedWindow) -> SavedWindow?) -> SavedContainer {
        var result = self
        result.children = children.compactMap { node in
            switch node {
                case .window(let window): return transform(window).map(SavedNode.window)
                case .container(let child):
                    let mapped = child.mapWindows(transform)
                    return mapped.children.isEmpty ? nil : .container(mapped)
            }
        }
        return result
    }
}

@MainActor
final class TemplateLibrary: ObservableObject {
    static let shared = TemplateLibrary(url: URL.applicationSupportDirectory.appending(path: airlockAppId).appending(path: "templates.json"))
    private let url: URL
    @Published private(set) var templates: [WorkspaceTemplate] = []
    @Published private(set) var running = false
    private var readError: Error?

    init(url: URL) {
        self.url = url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { templates = try JSONDecoder().decode([WorkspaceTemplate].self, from: Data(contentsOf: url)) }
        catch { readError = error }
    }

    func save(_ updated: [WorkspaceTemplate]) throws {
        if let readError { throw readError }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: url, options: .atomic)
        templates = updated
    }

    typealias Launch = @MainActor (WorkspaceTemplate.Slot, URL?, Workspace, RunSessionGuard) async throws -> Window

    func open(_ template: WorkspaceTemplate, name: String, folder: URL? = nil, launch: Launch? = nil) async throws {
        guard !running, let token: RunSessionGuard = .isServerEnabled, config.enableWindowManagement else { return }
        guard case .success = WorkspaceName.parse(name) else { throw TemplateError("Choose a valid workspace name without spaces.") }
        running = true
        defer { running = false }
        let workspace = try await runLightSession(.menuBarButton, token) {
            // Resolve after the session refresh, which collects unused, empty workspaces.
            let workspace = Workspace.get(byName: name)
            guard workspace.isEffectivelyEmpty else { throw TemplateError("Choose an empty workspace. \(name) is already in use.") }
            guard workspace.focusWorkspace() else { throw TemplateError("Could not switch to \(name).") }
            workspace.projectFolder = folder
            return workspace
        }

        var opened: [Int: Window] = [:]
        var failed: [String] = []
        for (index, slot) in template.slots.enumerated() {
            try token.validateAdmission()
            guard focus.workspace === workspace, config.enableWindowManagement else { throw CancellationError() }
            if let home = config.appWorkspaces[slot.bundle], home != name {
                failed.append("\(slot.bundle) is assigned to \(home)")
                continue
            }
            do {
                let request = launch ?? openWindow
                opened[index] = try await request(slot, folder, workspace, token)
            } catch is CancellationError { throw CancellationError() }
            catch { failed.append("\(slot.bundle) — \(error.localizedDescription)") }
        }
        try await runLightSession(.menuBarButton, token) {
            guard focus.workspace === workspace, config.enableWindowManagement else { throw CancellationError() }
            template.arrange(opened, in: workspace)
        }
        if !failed.isEmpty { throw TemplateError(failed.joined(separator: "\n")) }
    }

    private func openWindow(_ slot: WorkspaceTemplate.Slot, folder: URL?, workspace: Workspace, token: RunSessionGuard) async throws -> Window {
        let system = NSWorkspace.shared
        guard let url = system.urlForApplication(withBundleIdentifier: slot.bundle) else { throw TemplateError("App not installed.") }
        let before = Set(Workspace.all.flatMap(\.allLeafWindowsRecursive).map(\.windowId))
        let options = NSWorkspace.OpenConfiguration()
        if slot.opensFolder, let folder {
            _ = try await system.open([folder], withApplicationAt: url, configuration: options)
        } else if let app = MacApp.allAppsMap.values.first(where: { $0.rawAppBundleId == slot.bundle }),
                  Workspace.all.contains(where: { $0.allLeafWindowsRecursive.contains { $0.app.rawAppBundleId == slot.bundle } })
        {
            let io = CmdIo(stdin: .emptyStdin)
            guard try await SummonAppCommand.openNewWindow(appName: app.name ?? "", pids: [app.pid], on: workspace, io: io)
            else { throw TemplateError(io.stderr.joined(separator: "\n")) }
        } else {
            _ = try await system.openApplication(at: url, configuration: options)
        }
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            try token.validateAdmission()
            guard focus.workspace === workspace, config.enableWindowManagement else { throw CancellationError() }
            if let window = workspace.allLeafWindowsRecursive.first(where: {
                !before.contains($0.windowId) && $0.app.rawAppBundleId == slot.bundle && $0.layoutReason == .standard
            }) { return window }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw TemplateError("No new window appeared here. Existing windows were left in place.")
    }
}

struct TemplateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
