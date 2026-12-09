import AppKit
import Common

// Airlock can be the default web browser. macOS then sends every clicked link here, before any
// browser sees it, and Airlock passes it on so that it opens on the focused workspace. A browser
// that gets the link directly puts it in its most recently used window, on whatever workspace
// that window is, and focus follows it there.

/// Receives the links. Installed from `applicationWillFinishLaunching`, because a link that started
/// Airlock is delivered before the app finishes launching.
public final class AirlockAppDelegate: NSObject, NSApplicationDelegate {
    override public init() { super.init() }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetUrl(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL),
        )
    }

    @objc private func handleGetUrl(_ event: NSAppleEventDescriptor, withReplyEvent _: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: raw) else { return }
        // Apple events are delivered on the main thread
        MainActor.assumeIsolated { receiveLink(url) }
    }
}

/// Links that arrived before startup finished. Until then the config isn't loaded and the windows
/// aren't known, so Airlock can't tell which browser to use or where its windows are.
@MainActor private var linksWaitingForStartup: [URL] = []
@MainActor private var isReadyToOpenLinks = false
private let linkStartupTimeout: Duration = .seconds(5)

@MainActor
func receiveLink(_ url: URL) {
    if isReadyToOpenLinks {
        openLink(url)
        return
    }
    linksWaitingForStartup.append(url)
    // Startup can wait indefinitely, for example on the Accessibility prompt. A default browser
    // that swallows links is worse than one that opens them on the wrong workspace
    Task { @MainActor in
        try? await Task.sleep(for: linkStartupTimeout)
        openLinksThatWaitedForStartup()
    }
}

@MainActor
func startOpeningLinks() {
    isReadyToOpenLinks = true
    openLinksThatWaitedForStartup()
}

@MainActor
private func openLinksThatWaitedForStartup() {
    let links = linksWaitingForStartup
    linksWaitingForStartup = []
    links.forEach(openLink)
}

/// What Airlock does with a link
enum LinkOpenAction: Equatable {
    /// The browser has a window on the focused workspace: focus it, so the link opens as a tab there
    case tab(Window)
    /// The browser's windows are all on other workspaces: ask its process `pid` for a new window
    case newWindow(pid: pid_t)
    /// Hand the link to the browser and let it choose. Its new window, if it makes one, is
    /// detected on the focused workspace
    case forward

    static func == (lhs: LinkOpenAction, rhs: LinkOpenAction) -> Bool {
        switch (lhs, rhs) {
            case (.tab(let a), .tab(let b)): a === b
            case (.newWindow(let a), .newWindow(let b)): a == b
            case (.forward, .forward): true
            default: false
        }
    }
}

/// `canOpenNewWindow` is whether Airlock knows how to ask this browser for a new window
@MainActor
func linkOpenAction(browserBundleId: String, canOpenNewWindow: Bool) -> LinkOpenAction {
    // Paused or not managing windows: every workspace's windows are on screen, so nothing to protect
    guard config.enableWindowManagement, sessionCoordinator.isEnabled, !serverArgs.isReadOnly else { return .forward }
    let browserWindows = Workspace.all
        .flatMap(\.allLeafWindowsRecursive)
        .filter { $0.app.rawAppBundleId == browserBundleId && $0.layoutReason == .standard && !$0.staysHiddenByMacos }
    let withinReach = workspacesWithinReach(of: focus.workspace)
    let windowHere = browserWindows
        .filter { window in window.nodeWorkspace.map(withinReach.contains) ?? false }
        .max(by: { $0.focusRecency < $1.focusRecency })
    if let windowHere { return .tab(windowHere) }
    // No windows at all: the browser makes one by itself, and it lands here
    guard canOpenNewWindow, let mostRecent = browserWindows.max(by: { $0.focusRecency < $1.focusRecency }) else { return .forward }
    return .newWindow(pid: mostRecent.app.pid)
}

struct LinkBrowser: Equatable {
    let bundleId: String
    let url: URL
}

/// Airlock, or one of its variants such as the debug build. Handing a link to it sends the link
/// straight back here.
private func isAirlockBundleId(_ bundleId: String) -> Bool {
    bundleId == stableAirlockAppId || bundleId.hasPrefix(stableAirlockAppId + ".")
}

/// The configured browser if it is installed and isn't Airlock. Otherwise the first installed app
/// that opens web links and isn't Airlock.
func pickLinkBrowser(configured: LinkBrowser?, installed: [LinkBrowser]) -> LinkBrowser? {
    configured.flatMap { isAirlockBundleId($0.bundleId) ? nil : $0 } ?? installed.first { !isAirlockBundleId($0.bundleId) }
}

@MainActor
private func resolveLinkBrowser() -> LinkBrowser? {
    let configured = config.links.browser.flatMap { bundleId in
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId).map { LinkBrowser(bundleId: bundleId, url: $0) }
    }
    let usesConfigured = configured.map { !isAirlockBundleId($0.bundleId) } ?? false
    let installed = usesConfigured ? [] : NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
        .compactMap { url in Bundle(url: url)?.bundleIdentifier.map { LinkBrowser(bundleId: $0, url: url) } }
    return pickLinkBrowser(configured: configured, installed: installed)
}

@MainActor
private func openLink(_ url: URL) {
    guard let browser = resolveLinkBrowser() else {
        MessageModel.shared.message = Message(
            type: .runtime,
            description: "Airlock is the default web browser, but found no other browser to open the link with.",
            body: "Install a browser, or name one in the [links] table of the config:\n\n[links]\n    browser = 'com.google.Chrome'",
        )
        return
    }
    let newWindowArgs = config.links.newWindowArgs(browserBundleId: browser.bundleId)
    let isWebLink = url.scheme == "http" || url.scheme == "https"
    let action = linkOpenAction(browserBundleId: browser.bundleId, canOpenNewWindow: newWindowArgs != nil && isWebLink)
    let workspace = focus.workspace
    switch action {
        case .tab(let window):
            logEvent(LinkOpenedRecord(action: "tab", browserBundleId: browser.bundleId, workspace: workspace.name, windowId: window.windowId))
            guard let admission: RunSessionGuard = .isServerEnabled else { return forwardLink(url, to: browser) }
            Task {
                await withErrorReporting("Focusing the browser window for a link") {
                    // The session focuses the window in macOS when it ends
                    try await runLightSession(.linkOpened, admission) {
                        if window.isBound { _ = window.focusWindow() }
                    }
                }
                await waitUntilActive(window.app)
                forwardLink(url, to: browser)
            }
        case .newWindow(let pid):
            logEvent(LinkOpenedRecord(action: "new-window", browserBundleId: browser.bundleId, workspace: workspace.name, windowId: nil))
            markUserInitiatedFocusChange(source: .link)
            // The window is focused when Airlock detects it, whether or not macOS lets the browser activate
            summonedWindowRequest = SummonedWindowRequest(pid: pid, workspace: workspace, deadline: .now + summonedWindowTimeout)
            do {
                try runBrowser(browser, arguments: (newWindowArgs ?? []) + [url.absoluteString])
            } catch {
                summonedWindowRequest = nil
                reportAppError(error, operation: "Asking \(browser.bundleId) for a new window")
                forwardLink(url, to: browser)
            }
        case .forward:
            logEvent(LinkOpenedRecord(action: "forward", browserBundleId: browser.bundleId, workspace: workspace.name, windowId: nil))
            markUserInitiatedFocusChange(source: .link)
            forwardLink(url, to: browser)
    }
}

/// A browser opens a link in the window it saw become key last. Airlock has just asked macOS to
/// focus the window, and the browser has to hear about it before the link arrives.
@MainActor
private func waitUntilActive(_ app: any AbstractApp) async {
    guard let nsApp = (app as? MacApp)?.nsApp else { return }
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while !nsApp.isActive && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
    // macOS reports the app active slightly before the browser handles its own window becoming key
    try? await Task.sleep(for: .milliseconds(50))
}

@MainActor
private func forwardLink(_ url: URL, to browser: LinkBrowser) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    NSWorkspace.shared.open([url], withApplicationAt: browser.url, configuration: configuration) { _, error in
        guard let error else { return }
        Task { @MainActor in
            reportAppError(error, operation: "Opening a link with \(browser.bundleId)", userMessage: "Airlock could not open the link in your browser.")
        }
    }
}

/// Starts the browser's executable directly. A second copy of a running browser passes its
/// arguments to the first and exits, which `NSWorkspace` can't do without starting a new instance.
private func runBrowser(_ browser: LinkBrowser, arguments: [String]) throws {
    guard let executable = Bundle(url: browser.url)?.executableURL else {
        throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: browser.url.path])
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
}

/// Whether macOS sends web links to this copy of Airlock
@MainActor
var isAirlockDefaultBrowser: Bool {
    NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!).flatMap { Bundle(url: $0)?.bundleIdentifier } == airlockAppId
}

/// macOS asks the user to confirm, and `https` follows `http`. `completion` runs once the user
/// has answered
@MainActor
func makeAirlockDefaultBrowser(completion: @escaping @MainActor () -> Void) {
    NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http") { error in
        Task { @MainActor in
            // Declining the prompt is reported as an error too, and needs no message
            if let error { logAppError(error, operation: "Making Airlock the default web browser") }
            completion()
        }
    }
}
