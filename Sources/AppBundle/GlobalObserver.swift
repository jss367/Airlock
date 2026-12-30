import AppKit
import Common

enum GlobalObserver {
    @MainActor private static var inputTap: CFMachPort?

    /// A forwarded NSEvent can arrive after app activation and can name Airlock as the recipient.
    /// Capture the click target and launch keys before delivery, passing each event through unchanged.
    @MainActor
    private static func installInputMonitor() {
        let events: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.leftMouseDown.rawValue)
        if let tap = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                       eventsOfInterest: events, callback: { _, type, event, _ in
                                           MainActor.assumeIsolated {
                                               if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                                                   if let tap = GlobalObserver.inputTap { CGEvent.tapEnable(tap: tap, enable: true) }
                                                   return
                                               }
                                               let pid = pid_t(event.getIntegerValueField(.eventTargetUnixProcessID))
                                               if type == .leftMouseDown {
                                                   if pid != myPid { GlobalObserver.recordLeftMouseDown(event) }
                                                   return
                                               }
                                               guard type == .keyDown,
                                                     isLaunchKeyPress(keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)),
                                                                      isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0) else { return }
                                               let target = pid > 0 ? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier : nil
                                               GlobalObserver.recordLaunchKey(targetBundleId: target, capture: "annotated-session-tap")
                                           }
                                           return Unmanaged.passUnretained(event)
                                       }, userInfo: nil)
        {
            inputTap = tap
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        } else {
            NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { event in
                MainActor.assumeIsolated { recordLeftMouseDown(event.cgEvent) }
            }
            // Preserve the existing launch-key behavior if macOS cannot install a tap. The
            // global monitor's target PID is not a reliable source; use the frontmost app.
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                guard isLaunchKeyPress(keyCode: event.keyCode, isRepeat: event.isARepeat) else { return }
                MainActor.assumeIsolated { recordLaunchKey(targetBundleId: nil, capture: "global-monitor") }
            }
        }
    }

    @MainActor
    static func recordLeftMouseDown(_ event: CGEvent?) {
        // Prefer the recipient when a click passes through an overlay. Never guess the target
        // from the current pointer position, which may already be on another window.
        let recipient = event?.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) ?? 0
        let id = recipient > 0 ? recipient : event?.getIntegerValueField(.mouseEventWindowUnderMousePointer) ?? 0
        let clicked = id > 0 ? UInt32(exactly: id).flatMap { Window.get(byId: $0) } : nil
        markUserInitiatedFocusChange(source: .mouseDown, clickedWindow: clicked)
    }

    @MainActor
    private static func recordLaunchKey(targetBundleId: String?, capture: String) {
        guard let source = launchKeySourceBundleId(targetBundleId: targetBundleId,
                                                   frontmostBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                                                   observerBundleId: airlockAppId) else { return }
        markLaunchKeyPress(sourceAppBundleId: source, capture: capture)
        raycastAppLaunches.markReturn(sourceAppBundleId: source)
    }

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
        NSEvent.addGlobalMonitorForEvents(matching: [.rightMouseDown, .otherMouseDown]) { _ in
            Task { @MainActor in markUserInitiatedFocusChange(source: .mouseDown) }
        }
        installInputMonitor()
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
