import AppKit
import Common

struct SummonChromeCommand: Command {
    let args: SummonChromeCmdArgs
    let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) async throws -> Bool {
        let workspace = focus.workspace
        let name = config.chrome.profileName(workspace: workspace.name, override: args.profile)
        guard let selector = config.chrome.profiles[name] else {
            return io.err(name.isEmpty ? "Configure [chrome] before using summon-chrome" : "Unknown Chrome profile '\(name)'")
        }
        let profile: ChromeProfile
        switch selector {
            case .explicit(let configured):
                profile = configured
            case .email(let email):
                do {
                    profile = try await ChromeProfileAccess.resolve(email: email)
                } catch {
                    return io.err("Cannot resolve Chrome profile '\(name)'. \(error.localizedDescription)")
                }
        }
        return try await summonChrome(profile, on: workspace, io: io) {
            let id = KnownBundleId.chrome.rawValue
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
                return io.err("Google Chrome is not installed")
            }
            try runBrowser(LinkBrowser(bundleId: id, url: url), arguments: profile.launchArguments)
            return true
        }
    }
}

@MainActor
private func chromeWindow(_ profile: ChromeProfile, on workspace: Workspace) async throws -> Window? {
    let windows = workspace.allLeafWindowsRecursive.filter { $0.app.rawAppBundleId == KnownBundleId.chrome.rawValue }
    for window in windowsByFocusRecency(windows) {
        if try await profile.matches(title: window.title), window.nodeWorkspace === workspace { return window }
    }
    return nil
}

@MainActor
func summonChrome(_ profile: ChromeProfile, on workspace: Workspace, io: CmdIo, launch: () throws -> Bool) async throws -> Bool {
    let window = try await chromeWindow(profile, on: workspace)
    try Task.checkCancellation()
    try validateInheritedEnableIntent()
    guard focus.workspace === workspace else { return false }
    if let window {
        pendingChromeWindow = nil
        return summonAppWindow(window, to: workspace, io: io)
    }
    if let pending = pendingChromeWindow, pending.workspace === workspace, pending.profile == profile, pending.isCurrent {
        return true
    }
    guard try launch() else { return false }
    pendingChromeWindow = ChromeWindowRequest(profile: profile, workspace: workspace)
    return true
}

/// Chrome forwards the launch to its running process. Its PID alone cannot distinguish profiles.
@MainActor
final class ChromeWindowRequest {
    let profile: ChromeProfile
    let workspace: Workspace
    let deadline = Date.now + summonedWindowTimeout
    let admission = RunSessionGuard.enabled

    init(profile: ChromeProfile, workspace: Workspace) {
        self.profile = profile
        self.workspace = workspace
    }

    var isCurrent: Bool {
        focus.workspace === workspace && Date.now < deadline && (try? admission.validateAdmission()) != nil
    }
}

@MainActor var pendingChromeWindow: ChromeWindowRequest?

/// Chrome can supply the profile label after the first window detection. Retry on subsequent refreshes.
@MainActor
func focusPendingChromeWindow() async throws {
    guard let pending = pendingChromeWindow else { return }
    guard pending.isCurrent else {
        pendingChromeWindow = nil
        return
    }
    guard let window = try await chromeWindow(pending.profile, on: pending.workspace),
          pendingChromeWindow === pending, pending.isCurrent else { return }
    try Task.checkCancellation()
    pendingChromeWindow = nil
    if window.focusWindow() { window.nativeFocus(raise: true) }
}
