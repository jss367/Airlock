import AppKit
import Common

enum GlobalObserver {
    private static func onNotif(_ notification: Notification) {
        // Third line of defence against lock screen window. See: closedWindowsCache
        // Second and third lines of defence are technically needed only to avoid potential flickering
        if (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == lockScreenAppBundleId {
            return
        }
        let notifName = notification.name.rawValue
        if notifName == NSWorkspace.didActivateApplicationNotification.rawValue {
            // These observers are delivered on the main queue. Remember external apps even while
            // paused, before a UI resume can query the app that was active before Settings.
            let activatedApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { rememberExternalAppForUiResume(activatedApp) }
        }
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        let appBundleId = app?.bundleIdentifier
        let appPid = app?.processIdentifier ?? -1
        Task { @MainActor in
            if !sessionCoordinator.isEnabled { return }
            if notifName == NSWorkspace.didActivateApplicationNotification.rawValue {
                markRecentAppActivation()
                logEvent(AppActivatedRecord(appBundleId: appBundleId, pid: appPid))
                scheduleRefreshSession(.globalObserver(notifName), optimisticallyPreLayoutWorkspaces: true)
            } else {
                scheduleRefreshSession(.globalObserver(notifName))
            }
        }
    }

    private static func onHideApp(_ notification: Notification) {
        let notifName = notification.name.rawValue
        Task { @MainActor in
            guard let token: RunSessionGuard = .isServerEnabled else { return }
            await withErrorReporting("Handling an app visibility change") {
                try await runLightSession(.globalObserver(notifName), token) {
                    if config.automaticallyUnhideMacosHiddenApps {
                        if let w = prevFocus?.windowOrNil,
                           w.macAppUnsafe.nsApp.isHidden,
                           // "Hide others" (cmd-alt-h) -> don't force focus
                           // "Hide app" (cmd-h) -> force focus
                           MacApp.allAppsMap.values.count(where: { $0.nsApp.isHidden }) == 1
                        {
                            // Force focus
                            _ = w.focusWindow()
                            w.nativeFocus()
                        }
                        for app in MacApp.allAppsMap.values {
                            app.nsApp.unhide()
                        }
                    }
                }
            }
        }
    }

    /// Only mark space changes as user-initiated if no app activation preceded them.
    /// User-initiated: trackpad swipe, Ctrl+arrow, Mission Control (no preceding app activation).
    /// App-initiated: an app called activate() from another space (preceded by didActivateApplicationNotification).
    private static func onSpaceChange(_ notification: Notification) {
        let notifName = notification.name.rawValue
        Task { @MainActor in
            if !sessionCoordinator.isEnabled { return }
            if !hadRecentAppActivation {
                markUserInitiatedFocusChange(source: .spaceChange)
            }
            scheduleRefreshSession(.globalObserver(notifName))
        }
    }

    @MainActor
    static func initObserver() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main, using: onHideApp)
        nc.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: onSpaceChange)
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main, using: onNotif)

        // macOS activates the clicked app on mouse down, so the grace window has to open then. Opened
        // only on mouse up, it arrives after the activation was already judged and blocked as a steal
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in
            Task { @MainActor in markUserInitiatedFocusChange(source: .mouseDown) }
        }
        // A launcher activates the app a moment after Return, with no click and no Airlock hotkey
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard isLaunchKeyPress(keyCode: event.keyCode, isRepeat: event.isARepeat) else { return }
            // Capture before queuing: by the time the Task runs, the launched app may be frontmost.
            let pid = event.cgEvent.map { pid_t($0.getIntegerValueField(.eventTargetUnixProcessID)) } ?? 0
            let source = pid > 0 ? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier : NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            MainActor.assumeIsolated {
                markLaunchKeyPress(sourceAppBundleId: source)
                raycastAppLaunches.markReturn(sourceAppBundleId: source)
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
            Task { @MainActor in
                markUserInitiatedFocusChange(source: .mouseUp)
                guard let token: RunSessionGuard = .isServerEnabled else { return }
                do {
                    try await resetManipulatedWithMouseIfPossible()
                    let clickedMonitor = mouseLocation.monitorApproximation
                    switch true {
                        // Detect clicks on desktop of different monitors, if enabled.
                        case config.enableWindowManagement && config.focusWorkspaceOnMouseClick && clickedMonitor.activeWorkspace != focus.workspace:
                            _ = try await runLightSession(.globalObserverLeftMouseUp, token) {
                                clickedMonitor.activeWorkspace.focusWorkspace()
                            }
                        // Detect close button clicks for unfocused windows. Yes, kAXUIElementDestroyedNotification is that unreliable
                        // And trigger new window detection that could be delayed due to mouseDown event.
                        default:
                            scheduleRefreshSession(.globalObserverLeftMouseUp)
                    }
                } catch {
                    reportAppError(error, operation: "Handling a mouse click")
                }
            }
        }
    }
}
