@testable import AppBundle
import AppKit
import Common
import class SwiftUI.NSHostingView
import XCTest

@MainActor
final class AppSwitcherTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testWindowsByFocusRecencyIsGlobalAcrossContainers() {
        let workspace = Workspace.get(byName: name)
        var x1: Window!
        var x2: Window!
        var other: Window!
        workspace.rootTilingContainer.apply {
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                x1 = TestWindow.new(id: 1, parent: $0)
                other = TestWindow.new(id: 3, parent: $0)
            }
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                x2 = TestWindow.new(id: 2, parent: $0)
            }
            TestWindow.new(id: 4, parent: $0) // never focused
        }

        assertTrue(x1.focusWindow())
        assertTrue(x2.focusWindow())
        assertTrue(other.focusWindow())

        // other's container is now the most recent root child, but x2 was focused after x1
        assertEquals(windowsByFocusRecency(workspace.allLeafWindowsRecursive).map(\.windowId), [3, 2, 1, 4])
    }

    func testAppSwitchingWindowsFollowTheScope() {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let w1 = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        TestWindow.new(id: 2, parent: b.rootTilingContainer)
        assertTrue(w1.focusWindow())

        assertEquals(appSwitchingWindows(scope: .workspace, focusedWorkspace: a).map(\.windowId), [1])
        assertEquals(appSwitchingWindows(scope: .all, focusedWorkspace: a).map(\.windowId), [1, 2])
    }

    func testWorkspaceScopeReachesSharedWorkspaces() {
        config.sharedWorkspaces = ["chat"]
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let chat = Workspace.get(byName: "chat")
        let w1 = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        TestWindow.new(id: 2, parent: b.rootTilingContainer)
        let w3 = TestWindow.new(id: 3, parent: chat.rootTilingContainer)
        assertTrue(w1.focusWindow())

        assertEquals(appSwitchingWindows(scope: .workspace, focusedWorkspace: a).map(\.windowId), [1, 3])
        assertEquals(appSwitchingWindows(scope: .workspace, focusedWorkspace: b).map(\.windowId), [2, 3])

        // From the shared workspace, the way back is the workspace the user came from, not every workspace
        assertTrue(w3.focusWindow())
        assertEquals(appSwitchingWindows(scope: .workspace, focusedWorkspace: chat).map(\.windowId), [1, 3])
    }

    func testVisibleScopeCoversShownAndSharedWorkspaces() {
        config.sharedWorkspaces = ["chat"]
        let a = Workspace.get(byName: "a")
        let hidden = Workspace.get(byName: "hidden")
        let chat = Workspace.get(byName: "chat")
        let w1 = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        TestWindow.new(id: 2, parent: hidden.rootTilingContainer)
        TestWindow.new(id: 3, parent: chat.rootTilingContainer)
        assertTrue(w1.focusWindow())

        assertTrue(a.isVisible)
        assertEquals(hidden.isVisible, false)
        assertEquals(appSwitchingWindows(scope: .visible, focusedWorkspace: a).map(\.windowId), [1, 3])
    }

    func testToggleKeyGoesBackToTheConfiguredLocalScope() {
        assertEquals(appSwitcherLocalScope, .workspace)
        config.appSwitchingScope = .visible
        assertEquals(appSwitcherLocalScope, .visible)
        config.appSwitchingScope = .all
        assertEquals(appSwitcherLocalScope, .workspace)
    }

    func testVisibleWorkspacesStandInBeforeAnyUnsharedWorkspaceWasFocused() {
        let shown = focus.workspace
        shown.focusRecency = 0 // As if Airlock had started with the shared workspace focused
        config.sharedWorkspaces = ["chat"]
        let chat = Workspace.get(byName: "chat")
        TestWindow.new(id: 1, parent: Workspace.get(byName: "hidden").rootTilingContainer)

        assertEquals(workspacesWithinReach(of: chat), [shown, chat])
    }

    func testSameAppCyclingCrossesWorkspacesOnlyWithAllScope() async throws {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let w1 = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        TestWindow.new(id: 2, parent: b.rootTilingContainer)
        assertTrue(w1.focusWindow())

        try await parseCommand("focus same-app-next").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(focus.windowOrNil?.windowId, 1)

        config.appSwitchingScope = .all
        try await parseCommand("focus same-app-next").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(focus.windowOrNil?.windowId, 2)
        assertEquals(focus.workspace, b)
    }

    func testGroupedPreservingOrderKeepsFirstAppearanceOrder() {
        // (pid, windowId), most recently focused window first
        let windows = [(2, 20), (1, 10), (2, 21), (3, 30), (1, 11)]
        let groups = groupedPreservingOrder(windows, by: { $0.0 })

        // The app of the most recent window leads, so Cmd+Tab's second entry is the previous app
        assertEquals(groups.map(\.key), [2, 1, 3])
        assertEquals(groups.map { $0.items.map(\.1) }, [[20, 21], [10, 11], [30]])
    }

    func testThumbnailsLoadFromTheSelectedAppOnward() {
        let state = AppSwitcherState(groups: [group(pid: 1, windows: [10, 11]), group(pid: 2, windows: [20]), group(pid: 3, windows: [30, 31])], selectedAppIndex: 1)
        assertEquals(state.windowIdsFromSelectedApp, [20, 30, 31, 10, 11])

        state.cycleApp(offset: -1)
        assertEquals(state.windowIdsFromSelectedApp, [10, 11, 20, 30, 31])
    }

    func testContentWidthFitsIconsAndTilesWithinTheScreen() {
        // One app with one window is narrower than the minimum, which keeps the key hints to two lines
        assertEquals(AppSwitcherLayout().contentWidth(appCount: 1, maxWindowCount: 1, availableWidth: 2000), 400)
        // Three windows are wider than three icons
        assertEquals(AppSwitcherLayout().contentWidth(appCount: 3, maxWindowCount: 3, availableWidth: 2000), 912)
        // Beyond four windows the strip scrolls instead of growing
        assertEquals(
            AppSwitcherLayout().contentWidth(appCount: 3, maxWindowCount: 9, availableWidth: 2000),
            AppSwitcherLayout().contentWidth(appCount: 3, maxWindowCount: 4, availableWidth: 2000),
        )
        // Many apps widen the panel, but never past the screen
        assertEquals(AppSwitcherLayout().contentWidth(appCount: 12, maxWindowCount: 1, availableWidth: 2000), 1542)
        assertEquals(AppSwitcherLayout().contentWidth(appCount: 12, maxWindowCount: 1, availableWidth: 900), 900)
    }

    func testPreferredMinimumWidthYieldsToNarrowScreensAtEverySize() {
        for size in AppSwitcherSize.allCases {
            let layout = AppSwitcherLayout(size: size)
            for available: CGFloat in [0, 240, 320, 360] {
                assertEquals(layout.contentWidth(appCount: 1, maxWindowCount: 1, availableWidth: available), available)
                assertEquals(layout.contentWidth(appCount: 30, maxWindowCount: 9, availableWidth: available), available)
            }
        }
    }

    func testTallSwitcherScrollsWithinTheScreenWithoutShrinkingTiles() throws {
        _ = NSApplication.shared
        let state = AppSwitcherState(groups: [group(pid: 1, windows: [10])], selectedAppIndex: 0, pointerLocation: { .zero })
        for size in AppSwitcherSize.allCases {
            let layout = AppSwitcherLayout(size: size)
            let content = appSwitcherContentView(state: state, layout: layout, availableSize: CGSize(width: 800, height: 400))
            let scrolling = try XCTUnwrap(content as? NSScrollView)
            let document = try XCTUnwrap(scrolling.documentView)
            assertEquals(content.frame.height, 400)
            XCTAssertLessThanOrEqual(content.frame.width, 800)
            XCTAssertTrue(scrolling.hasVerticalScroller)
            XCTAssertGreaterThan(document.frame.height, content.frame.height)
            let top = scrolling.contentView.bounds.origin
            let bottom = document.isFlipped ? document.frame.height - scrolling.contentSize.height : 0
            scrolling.contentView.scroll(to: NSPoint(x: 0, y: bottom))
            XCTAssertNotEqual(scrolling.contentView.bounds.origin, top) // The footer is reachable.
        }
    }

    func testBoundedViewportSurvivesInstallationInAHiddenWindow() throws {
        _ = NSApplication.shared
        let state = AppSwitcherState(groups: [group(pid: 1, windows: [10])], selectedAppIndex: 0, pointerLocation: { .zero })
        let content = appSwitcherContentView(state: state, layout: AppSwitcherLayout(size: .large), availableSize: CGSize(width: 800, height: 400))
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let frame = appSwitcherPanelFrame(contentSize: content.frame.size, visibleFrame: NSRect(x: -1000, y: 40, width: 800, height: 400))
        window.contentView = content
        window.setFrame(frame, display: false) // Never order the test window on screen.
        content.layoutSubtreeIfNeeded()
        let scrolling = try XCTUnwrap(content as? NSScrollView)
        let document = try XCTUnwrap(scrolling.documentView)
        assertEquals(content.frame.size, frame.size)
        let top = document.isFlipped ? 0 : max(0, document.frame.height - scrolling.contentSize.height)
        assertEquals(scrolling.contentView.bounds.minY, top)
    }

    func testSwitcherThatFitsKeepsItsNaturalContentView() {
        _ = NSApplication.shared
        let state = AppSwitcherState(groups: [group(pid: 1, windows: [10])], selectedAppIndex: 0, pointerLocation: { .zero })
        let content = appSwitcherContentView(state: state, layout: AppSwitcherLayout(), availableSize: CGSize(width: 1400, height: 900))
        XCTAssertFalse(content is NSScrollView)
        assertEquals(content.frame.width, 460)
        XCTAssertLessThanOrEqual(content.frame.height, 900)
    }

    func testAppIconsWrapAndKeepTheirHeightWhileCycling() {
        _ = NSApplication.shared
        for size in AppSwitcherSize.allCases {
            let layout = AppSwitcherLayout(size: size)
            // Room for exactly five app icons, including the row's outer padding.
            let width = 5 * (layout.iconLabelWidth + 2 * layout.itemPadding)
                + 4 * layout.iconSpacing + 2 * layout.rowPadding.width
            func hosting(appCount: Int) -> (AppSwitcherState, NSHostingView<AppSwitcherContent>) {
                let groups = (1 ... appCount).map { group(pid: Int32($0), windows: [UInt32($0)]) }
                let state = AppSwitcherState(groups: groups, selectedAppIndex: appCount - 1, pointerLocation: { .zero })
                return (state, NSHostingView(rootView: AppSwitcherContent(state: state, width: width, layout: layout)))
            }
            let (_, singleRow) = hosting(appCount: 5)
            let (state, multipleRows) = hosting(appCount: 10)
            let singleSize = singleRow.fittingSize
            let wrappedSize = multipleRows.fittingSize
            assertEquals(wrappedSize.width, singleSize.width)
            XCTAssertGreaterThan(wrappedSize.height, singleSize.height + layout.iconSize)
            // Reverse opening selects the last app; forward/reverse cycling keeps the same rows.
            for offset in [1, 1, -1, -1] {
                state.cycleApp(offset: offset)
                multipleRows.layoutSubtreeIfNeeded()
                assertEquals(multipleRows.fittingSize, wrappedSize)
            }
        }
    }

    func testOverflowRevealsReverseOpeningAndForwardAndReverseAppSelections() async throws {
        _ = NSApplication.shared
        for size in AppSwitcherSize.allCases {
            let groups = (1 ... 20).map { group(pid: Int32($0), windows: [UInt32($0)]) }
            // Shift+Cmd+Tab from the most recent app opens on the last app.
            let state = AppSwitcherState(groups: groups, selectedAppIndex: groups.count - 1, pointerLocation: { .zero })
            let content = appSwitcherContentView(state: state, layout: AppSwitcherLayout(size: size), availableSize: CGSize(width: 600, height: 400))
            let scrolling = try XCTUnwrap(content as? NSScrollView)
            let document = try XCTUnwrap(scrolling.documentView)
            let window = NSWindow(contentRect: content.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = content // Exercise layout in a window without showing it or installing monitors.
            await settleSwitcherLayout(content)
            let documentSize = document.frame.size
            let viewportSize = content.frame.size
            let icons = switcherIconViews(in: document)
            assertEquals(icons.count, groups.count)
            let iconFrames = icons.map { $0.convert($0.bounds, to: document) }
            XCTAssertGreaterThan(documentSize.height, viewportSize.height)
            assertSelectedIconVisible(in: scrolling)

            // Cross every row in both directions, including last-to-first and first-to-last wrap.
            for offset in Array(repeating: 1, count: groups.count) + Array(repeating: -1, count: groups.count) {
                state.cycleApp(offset: offset)
                await settleSwitcherLayout(content)
                assertSelectedIconVisible(in: scrolling)
                assertEquals(content.frame.size, viewportSize)
                assertEquals(document.frame.size, documentSize)
                assertEquals(icons.map { $0.convert($0.bounds, to: document) }, iconFrames)
            }
        }
    }

    func testOverflowDoesNotUndoMouseScrollingOrRevealHoveredApps() async throws {
        _ = NSApplication.shared
        var pointer = CGPoint.zero
        let groups = (1 ... 20).map { group(pid: Int32($0), windows: [UInt32($0)]) }
        let state = AppSwitcherState(groups: groups, selectedAppIndex: 19, pointerLocation: { pointer })
        let content = appSwitcherContentView(state: state, layout: AppSwitcherLayout(), availableSize: CGSize(width: 600, height: 400))
        let scrolling = try XCTUnwrap(content as? NSScrollView)
        let document = try XCTUnwrap(scrolling.documentView)
        let window = NSWindow(contentRect: content.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = content
        await settleSwitcherLayout(content)
        assertSelectedIconVisible(in: scrolling)

        let top = document.isFlipped ? 0 : max(0, document.frame.height - scrolling.contentSize.height)
        scrolling.contentView.scroll(to: NSPoint(x: 0, y: top))
        scrolling.reflectScrolledClipView(scrolling.contentView)
        let manualOrigin = scrolling.contentView.bounds.origin
        // A title update and relayout must not pull a manually scrolled viewport back to selection.
        state.groups[0].windows[0].title = "Updated title"
        await settleSwitcherLayout(content)
        assertEquals(scrolling.contentView.bounds.origin, manualOrigin)

        pointer.x += 10
        state.hoverApp(at: 18)
        await settleSwitcherLayout(content)
        assertEquals(state.selectionCameFromKeyboard, false)
        assertEquals(scrolling.contentView.bounds.origin, manualOrigin)

        state.cycleApp(offset: 1)
        await settleSwitcherLayout(content)
        assertSelectedIconVisible(in: scrolling)
        XCTAssertNotEqual(scrolling.contentView.bounds.origin, manualOrigin)
    }

    private func settleSwitcherLayout(_ content: NSView) async {
        // Let SwiftUI publish selection, place the background views, and run the deferred reveal.
        for _ in 0 ..< 3 {
            content.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(10))
        }
        content.layoutSubtreeIfNeeded()
    }

    private func switcherIconViews(in view: NSView) -> [AppSwitcherIconVisibilityView] {
        if let icon = view as? AppSwitcherIconVisibilityView { return [icon] }
        return view.subviews.flatMap { switcherIconViews(in: $0) }
    }

    private func assertSelectedIconVisible(in scrolling: NSScrollView, file: StaticString = #filePath, line: UInt = #line) {
        guard let document = scrolling.documentView else {
            XCTFail("Missing switcher document", file: file, line: line)
            return
        }
        let selected = switcherIconViews(in: document).filter(\.revealSelection)
        XCTAssertEqual(selected.count, 1, file: file, line: line)
        guard let icon = selected.first else { return }
        let rect = icon.convert(icon.bounds, to: document)
        XCTAssertFalse(rect.isEmpty, file: file, line: line)
        XCTAssertTrue(document.visibleRect.insetBy(dx: -0.5, dy: -0.5).contains(rect), "Selected icon \(rect) outside \(document.visibleRect)", file: file, line: line)
    }

    func testPanelFrameFitsShortAndOffsetVisibleScreens() {
        for visible in [NSRect(x: -1200, y: 40, width: 1100, height: 535), NSRect(x: 70, y: 25, width: 600, height: 400)] {
            for size in [CGSize(width: 2000, height: 1000), CGSize(width: 400, height: 200)] {
                let frame = appSwitcherPanelFrame(contentSize: size, visibleFrame: visible)
                assertEquals(frame.intersection(visible), frame)
                assertEquals(frame.midX, visible.midX)
            }
        }
    }

    func testSizesScaleThePicturesAndKeepTextReadable() {
        let small = AppSwitcherLayout(size: .small)
        let medium = AppSwitcherLayout(size: .medium)
        let large = AppSwitcherLayout(size: .large)
        assertEquals([small, medium, large].map(\.iconSize), [64, 80, 100])
        assertEquals([small, medium, large].map(\.thumbnailSize.width), [211, 264, 330])
        // Captures follow the tile, so a larger switcher isn't drawn from a smaller picture
        assertEquals(large.thumbnailMaxPixelDimension, 660)
        // Text moves half as far as the pictures
        assertEquals([small, medium, large].map { $0.fontSize(12) }, [10.8, 12, 13.5])
        // Every size still fits the screen
        for layout in [small, medium, large] {
            assertEquals(layout.contentWidth(appCount: 30, maxWindowCount: 9, availableWidth: 1000), 1000)
        }
    }

    func testStoredSwitcherSizeFallsBackToMedium() {
        assertEquals(ExperimentalUISettings.appSwitcherSize(storedValue: nil), .medium)
        assertEquals(ExperimentalUISettings.appSwitcherSize(storedValue: "huge"), .medium)
        for size in AppSwitcherSize.allCases {
            assertEquals(ExperimentalUISettings.appSwitcherSize(storedValue: size.rawValue), size)
        }
    }

    func testHoverWaitsForThePointerToMove() {
        var pointer = CGPoint(x: 100, y: 100)
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 1, pointerLocation: { pointer })

        // The panel opened under a resting pointer: the keyboard's selection stands
        state.hoverApp(at: 2)
        assertEquals(state.selectedAppIndex, 1)

        pointer.x += 10
        state.hoverApp(at: 2)
        assertEquals(state.selectedAppIndex, 2)
        assertEquals(state.selectedWindowIndex, 0)
        assertEquals(state.selectionCameFromKeyboard, false)

        state.hoverWindow(at: 1)
        assertEquals(state.selectedWindowIndex, 1)
    }

    func testKeyboardSelectionHoldsUntilThePointerMovesAgain() {
        var pointer = CGPoint(x: 100, y: 100)
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0, pointerLocation: { pointer })
        pointer.x += 10
        state.hoverApp(at: 2)
        assertEquals(state.selectedAppIndex, 2)

        // The row scrolls under the pointer after a key press, which reports a hover without any movement
        state.cycleApp(offset: 1)
        assertEquals(state.selectedAppIndex, 0)
        assertEquals(state.selectionCameFromKeyboard, true)
        state.hoverApp(at: 2)
        assertEquals(state.selectedAppIndex, 0)

        pointer.y += 10
        state.hoverApp(at: 2)
        assertEquals(state.selectedAppIndex, 2)
    }

    func testClickSelectsWithoutPointerMovement() {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0, pointerLocation: { .zero })
        state.selectApp(at: 2)
        assertEquals(state.selectedAppIndex, 2)
        state.selectWindow(at: 1)
        assertEquals(state.selectedWindowIndex, 1)

        // Out-of-range items are ignored
        state.selectApp(at: 7)
        state.selectWindow(at: 7)
        assertEquals(state.selectedAppIndex, 2)
        assertEquals(state.selectedWindowIndex, 1)
    }

    func testClosingTheSelectedWindowKeepsASelection() async throws {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 2, pointerLocation: { .zero })
        state.cycleWindow(offset: 1)

        // The last window of an app: selection falls back to the window before it
        try await confirmClose(31, in: state)
        assertEquals(state.selectedGroup?.windows.map(\.windowId), [30])
        assertEquals(state.selectedWindowIndex, 0)

        // An app's only window: the app goes too, and selection moves to the last app left
        try await confirmClose(30, in: state)
        assertEquals(state.groups.map(\.pid), [1, 2])
        assertEquals(state.selectedAppIndex, 1)
    }

    func testQuittingEveryAppEmptiesTheList() {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0, pointerLocation: { .zero })
        assertEquals(state.quitApp(pid: 1, requestQuit: { true }), true)
        assertEquals(state.selectedGroup?.pid, 2)
        assertEquals(state.quitApp(pid: 2, requestQuit: { true }), true)
        assertEquals(state.quitApp(pid: 3, requestQuit: { true }), true)
        assertTrue(state.groups.isEmpty)
        assertNil(state.selectedGroup)
        assertNil(state.reserveAppForQuit())
        assertNil(state.reserveWindowForClose())
    }

    func testFailedQuitKeepsTheLastAppAndSelection() {
        let state = AppSwitcherState(groups: [group(pid: 1, windows: [10, 11])], selectedAppIndex: 0)
        state.cycleWindow(offset: 1)
        assertEquals(state.quitApp(pid: 1, requestQuit: { false }), false)
        assertEquals(state.groups.map(\.pid), [1])
        assertEquals(state.selectedWindowIndex, 1)
        assertEquals(state.quitApp(pid: 1, requestQuit: { true }), true)
        assertTrue(state.groups.isEmpty)
    }

    func testQuitRemovesTheRequestedAppAfterSelectionChanges() {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0)
        let target = state.selectedGroup!.pid
        state.cycleApp(offset: 2)
        state.cycleWindow(offset: 1)
        assertEquals(state.quitApp(pid: target, requestQuit: { true }), true)
        assertEquals(state.groups.map(\.pid), [2, 3])
        assertEquals(state.selectedGroup?.pid, 3)
        assertEquals(state.selectedWindowIndex, 1)
        var requestedMissingApp = false
        assertEquals(state.quitApp(pid: target, requestQuit: { requestedMissingApp = true; return true }), false)
        assertEquals(requestedMissingApp, false)
    }

    func testQuittingALaterAppPreservesTheSelectedWindow() {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0)
        state.cycleWindow(offset: 1)
        assertEquals(state.quitApp(pid: 3, requestQuit: { true }), true)
        assertEquals(state.selectedGroup?.pid, 1)
        assertEquals(state.selectedWindowIndex, 1)

        // Removing the selected app still selects the next app's first window.
        assertEquals(state.quitApp(pid: 1, requestQuit: { true }), true)
        assertEquals(state.selectedGroup?.pid, 2)
        assertEquals(state.selectedWindowIndex, 0)
    }

    func testFailedCloseKeepsTheLastWindow() async throws {
        let state = AppSwitcherState(groups: [group(pid: 1, windows: [10])], selectedAppIndex: 0)
        do {
            _ = try await state.closeWindowAfterConfirmation(windowId: 10) { throw NSError(domain: "test", code: 1) }
            XCTFail("A failed close must rethrow")
        } catch {}
        assertEquals(state.selectedGroup?.windows.map(\.windowId), [10])
        try await confirmClose(10, in: state)
        assertTrue(state.groups.isEmpty)
    }

    func testClosingCapturedWindowPreservesNewSelection() async throws {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0)
        state.cycleWindow(offset: 1)
        try await confirmClose(10, in: state)
        assertEquals(state.selectedGroup?.windows[safe: state.selectedWindowIndex]?.windowId, 11)

        state.cycleApp(offset: 2)
        state.cycleWindow(offset: 1)
        try await confirmClose(11, in: state)
        assertEquals(state.selectedGroup?.pid, 3)
        assertEquals(state.selectedGroup?.windows[safe: state.selectedWindowIndex]?.windowId, 31)
    }

    func testRapidCloseReservationsAdvanceWithoutHidingWindows() async throws {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0)
        assertEquals(state.reserveWindowForClose(), 10)
        assertEquals(state.reserveWindowForClose(), 11)
        assertEquals(state.reserveWindowForClose(), 20)
        assertEquals(state.groups.flatMap { $0.windows.map(\.windowId) }, [10, 11, 20, 30, 31])
        assertEquals(state.reserveWindowForClose(), 30)
        assertEquals(state.reserveWindowForClose(), 31)
        assertNil(state.reserveWindowForClose())

        // A failed admission releases its target without removing it or another reservation.
        state.finishClosingWindow(10)
        assertEquals(state.reserveWindowForClose(), 10)
        try await confirmClose(11, in: state)
        state.finishClosingWindow(11)
        assertNil(state.reserveWindowForClose())
    }

    func testCloseReservationsRespectNewSelectionsAndLastWindowFallback() {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 2)
        state.cycleWindow(offset: 1)
        assertEquals(state.reserveWindowForClose(), 31)
        assertEquals(state.reserveWindowForClose(), 30)
        assertEquals(state.reserveWindowForClose(), 20)
        state.selectApp(at: 0)
        state.selectWindow(at: 1)
        assertEquals(state.reserveWindowForClose(), 11)
        assertEquals(state.reserveWindowForClose(), 10)
        assertNil(state.reserveWindowForClose())
    }

    func testCloseWaitsForConfirmationAndRetainsRejectedTarget() async throws {
        let state = AppSwitcherState(groups: [group(pid: 1, windows: [10])], selectedAppIndex: 0)
        let rejected = try await state.closeWindowAfterConfirmation(windowId: 10) {
            await Task.yield()
            assertEquals(state.selectedGroup?.windows.map(\.windowId), [10])
            return false
        }
        assertEquals(rejected, false)
        assertEquals(state.selectedGroup?.windows.map(\.windowId), [10])
        let accepted = try await state.closeWindowAfterConfirmation(windowId: 10) {
            await Task.yield()
            assertEquals(state.selectedGroup?.windows.map(\.windowId), [10])
            return true
        }
        assertEquals(accepted, true)
        assertTrue(state.groups.isEmpty)
    }

    func testRapidQuitReservationsAdvanceAndReleaseOnFailure() {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0)
        assertEquals(state.reserveAppForQuit(), 1)
        assertEquals(state.reserveAppForQuit(), 2)
        assertEquals(state.reserveAppForQuit(), 3)
        assertNil(state.reserveAppForQuit())
        assertEquals(state.groups.map(\.pid), [1, 2, 3])
        assertEquals(state.quitApp(pid: 1, requestQuit: { false }), false)
        state.finishQuittingApp(1)
        assertEquals(state.reserveAppForQuit(), 1)
        assertEquals(state.quitApp(pid: 2, requestQuit: { true }), true)
        state.finishQuittingApp(2)
        assertNil(state.reserveAppForQuit())
    }

    func testQuitReservationsRespectNewSelectionAndCloseSkipsQuittingApps() {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 2)
        assertEquals(state.reserveAppForQuit(), 3)
        assertEquals(state.reserveWindowForClose(), 20)
        state.selectApp(at: 0)
        assertEquals(state.reserveAppForQuit(), 1)
        assertNil(state.reserveAppForQuit()) // App 2's only window is already reserved for close.
        assertNil(state.reserveWindowForClose())
        state.finishQuittingApp(1)
        assertEquals(state.reserveWindowForClose(), 10)
    }

    func testQuitSkipsFullyCloseReservedAppsAndRecoversAfterFailure() async throws {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0)
        assertEquals(state.reserveWindowForClose(), 10)
        assertEquals(state.reserveWindowForClose(), 11)
        assertEquals(state.reserveAppForQuit(), 2)
        assertEquals(state.reserveAppForQuit(), 3)
        assertNil(state.reserveAppForQuit())

        // A failed close restores eligibility without disturbing other pending quits.
        state.finishClosingWindow(10)
        assertEquals(state.reserveAppForQuit(), 1)
        state.finishQuittingApp(1)
        try await confirmClose(11, in: state)
        state.finishClosingWindow(11)
        assertEquals(state.reserveAppForQuit(), 1)
        assertEquals(state.selectedGroup?.windows.map(\.windowId), [10])
    }

    func testQuitFallsBackPastASelectedAppWithItsLastWindowReserved() {
        let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 2)
        assertEquals(state.reserveWindowForClose(), 30)
        assertEquals(state.reserveWindowForClose(), 31)
        assertEquals(state.reserveAppForQuit(), 2)
        assertEquals(state.reserveAppForQuit(), 1)
        assertNil(state.reserveAppForQuit())
    }

    func testQueuedQuitWaitsForPartialCloseSuccessOrFailure() async {
        for closeSucceeds in [true, false] {
            let state = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0)
            let queue = AppSwitcherActionQueue()
            let windowId = state.reserveWindowForClose()!
            let pid = state.reserveAppForQuit()!
            assertEquals(windowId, 10)
            assertEquals(pid, 1)
            var resumeClose: CheckedContinuation<Void, Never>?
            var order: [String] = []
            queue.enqueue {
                defer { state.finishClosingWindow(windowId) }
                order.append("close started")
                _ = try? await state.closeWindowAfterConfirmation(windowId: windowId) {
                    await withCheckedContinuation { resumeClose = $0 }
                    if !closeSucceeds { throw NSError(domain: "test", code: 1) }
                    return true
                }
                order.append("close finished")
            }
            while resumeClose == nil { await Task.yield() }
            let finished = queue.enqueue {
                defer { state.finishQuittingApp(pid) }
                order.append("quit")
                assertEquals(state.groups.first?.windows.count, closeSucceeds ? 1 : 2)
                assertEquals(state.quitApp(pid: pid, requestQuit: { true }), true)
            }
            state.selectApp(at: 2)
            state.selectWindow(at: 1)
            await Task.yield()
            assertEquals(order, ["close started"])
            resumeClose?.resume()
            await finished.value
            assertEquals(order, ["close started", "close finished", "quit"])
            assertEquals(state.selectedGroup?.pid, 3)
            assertEquals(state.selectedGroup?.windows[safe: state.selectedWindowIndex]?.windowId, 31)
        }
    }

    func testReopenedPanelSharesPendingTargetsAndOrdering() async {
        for closeSucceeds in [true, false] {
            let queue = AppSwitcherActionQueue()
            let oldState = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0, actionQueue: queue)
            let first = oldState.reserveWindowForClose()!
            var resumeClose: CheckedContinuation<Void, Never>?
            var order: [UInt32] = []
            queue.enqueue {
                defer { oldState.finishClosingWindow(first) }
                _ = try? await oldState.closeWindowAfterConfirmation(windowId: first) {
                    await withCheckedContinuation { resumeClose = $0 }
                    order.append(first)
                    return closeSucceeds
                }
            }
            while resumeClose == nil { await Task.yield() }
            // The panel is replaced while its previously accepted action is suspended.
            let reopened = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0, actionQueue: queue)
            let second = reopened.reserveWindowForClose()!
            assertEquals(second, 11)
            let finished = queue.enqueue {
                defer { reopened.finishClosingWindow(second) }
                order.append(second)
                _ = try? await reopened.closeWindowAfterConfirmation(windowId: second) { true }
            }
            await Task.yield()
            assertTrue(order.isEmpty)
            resumeClose?.resume()
            await finished.value
            assertEquals(order, [10, 11])
            assertEquals(reopened.groups.first?.windows.map(\.windowId), closeSucceeds ? [20] : [10])
            assertEquals(oldState.groups.map(\.pid), reopened.groups.map(\.pid))
            assertEquals(reopened.reserveWindowForClose(), closeSucceeds ? 20 : 10)
        }
    }

    func testRefreshedTitlesApplyToTheCurrentList() async {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let state = AppSwitcherState(
            groups: [group(pid: 1, windows: [1]), group(pid: 2, windows: [2])],
            selectedAppIndex: 0,
            pointerLocation: { .zero },
        )

        var reported: [UInt32: String] = [:]
        await state.refreshWindowTitles { windowId, title in
            reported[windowId] = title
            // Window 2's app is quit from the switcher while titles are still loading
            if windowId == 1 { assertEquals(state.quitApp(pid: 2, requestQuit: { true }), true) }
        }

        assertEquals(reported, [1: "TestWindow(1)", 2: "TestWindow(2)"])
        assertEquals(state.groups.map { $0.windows.map(\.title) }, [["TestWindow(1)"]])
    }

    func testQuickTapOfACmdShortcutKeepsRecencyOrder() {
        assertEquals(appSwitcherOrder(isCmdHeld: true, hotkeyModifiers: [.command]), .recency)
        // Cmd went up before the command ran. It is still a Cmd+Tab, so it flips to the previous app
        assertEquals(appSwitcherOrder(isCmdHeld: false, hotkeyModifiers: [.command]), .recency)
        assertEquals(appSwitcherOrder(isCmdHeld: false, hotkeyModifiers: [.command, .shift]), .recency)

        // Nothing is held between repeated calls, so only a fixed order reaches every app
        assertEquals(appSwitcherOrder(isCmdHeld: false, hotkeyModifiers: nil), .tree)
        assertEquals(appSwitcherOrder(isCmdHeld: false, hotkeyModifiers: [.option]), .tree)
        // A CLI call made while Cmd happens to be down opens the panel, which lists by recency
        assertEquals(appSwitcherOrder(isCmdHeld: true, hotkeyModifiers: nil), .recency)
    }

    func testReleasePollCommitsWhenNoEventReportsTheRelease() {
        var isCommandDown = true
        var releases = 0
        let poll = AppSwitcherReleasePoll(isCommandDown: { isCommandDown }, onRelease: { releases += 1 })

        poll.tick()
        poll.tick()
        assertEquals(releases, 0)

        // The first tick after a release leaves it to the event monitors
        isCommandDown = false
        poll.tick()
        assertEquals(releases, 0)
        poll.tick()
        assertEquals(releases, 1)
    }

    func testReleasePollStartsOverWhenCmdGoesBackDown() {
        var isCommandDown = false
        var releases = 0
        let poll = AppSwitcherReleasePoll(isCommandDown: { isCommandDown }, onRelease: { releases += 1 })

        poll.tick()
        isCommandDown = true
        poll.tick()
        isCommandDown = false
        poll.tick()
        assertEquals(releases, 0)
        poll.tick()
        assertEquals(releases, 1)
    }

    func testOnlyTheFallbacksCountAsMissedReleases() {
        assertEquals(AppSwitcherCommitTrigger.cmdUpDuringOpen.isMissedRelease, true)
        assertEquals(AppSwitcherCommitTrigger.releasePoll.isMissedRelease, true)
        assertEquals(AppSwitcherCommitTrigger.cmdUpBeforeOpen.isMissedRelease, false)
        assertEquals(AppSwitcherCommitTrigger.releaseEvent.isMissedRelease, false)
        assertEquals(AppSwitcherCommitTrigger.click.isMissedRelease, false)
    }

    func testSpotlightShortcutOnlyInterceptsCommandSpace() throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true))
        event.flags = .maskCommand
        XCTAssertTrue(appSwitcherSpaceShortcut(.keyDown, event))
        for flags: CGEventFlags in [[], [.maskCommand, .maskShift], [.maskCommand, .maskControl], [.maskCommand, .maskAlternate]] {
            event.flags = flags
            XCTAssertFalse(appSwitcherSpaceShortcut(.keyDown, event))
        }
        event.flags = .maskCommand
        XCTAssertFalse(appSwitcherSpaceShortcut(.keyUp, event))
        event.setIntegerValueField(.keyboardEventKeycode, value: 48)
        XCTAssertFalse(appSwitcherSpaceShortcut(.keyDown, event))
    }

    func testKeyActions() {
        func action(_ keyCode: UInt16, shift: Bool = false, isRepeat: Bool = false) -> AppSwitcherKeyAction? {
            appSwitcherKeyAction(keyCode: keyCode, hasShift: shift, isRepeat: isRepeat)
        }
        assertEquals(action(48), .cycleApp(offset: 1)) // Tab
        assertEquals(action(48, shift: true), .cycleApp(offset: -1))
        assertEquals(action(124), .cycleApp(offset: 1)) // Right
        assertEquals(action(123), .cycleApp(offset: -1)) // Left
        assertEquals(action(125), .cycleWindow(offset: 1)) // Down
        assertEquals(action(126), .cycleWindow(offset: -1)) // Up
        assertEquals(action(38), .cycleWindow(offset: -1)) // J moves left
        assertEquals(action(40), .cycleWindow(offset: 1)) // K moves right
        assertEquals(action(13), .closeWindow) // w
        assertEquals(action(12), .quitApp) // q
        assertEquals(action(53), .cancel) // Escape
        assertEquals(action(0), .toggleScope)
        assertEquals(action(49), .toggleScope)
        assertEquals(action(36), .bringHere)
        assertEquals(action(49, isRepeat: true), .ignore)

        // A held key repeats arrows but never closes or quits again
        assertEquals(action(124, isRepeat: true), .cycleApp(offset: 1))
        assertEquals(action(13, isRepeat: true), .ignore)
        assertEquals(action(12, isRepeat: true), .ignore)
    }

    func testFooterHintsComeFromTheKeysTheSwitcherHandles() {
        assertEquals(appSwitcherKeyHints.map(\.title), ["Apps", "Windows", "Toggle scope", "Bring here", "Close window", "Quit app", "Cancel"])
        assertEquals(appSwitcherKeyHints.first?.symbols, ["⇥", "←", "→"])
        assertEquals(appSwitcherKeyHints.first?.accessibilityLabel, "Apps: Tab, Left Arrow, Right Arrow")

        // Every key is handled as the table says, and shows up in exactly one hint
        assertEquals(Set(appSwitcherKeys.map(\.keyCode)).count, appSwitcherKeys.count)
        for key in appSwitcherKeys {
            assertEquals(appSwitcherKeyAction(keyCode: key.keyCode, hasShift: false, isRepeat: false), key.action)
            assertEquals(appSwitcherKeyHints.count { $0.title == key.action.hintTitle && $0.symbols.contains(key.symbol) }, 1)
        }
        assertEquals(appSwitcherKeyHints.flatMap(\.symbols).count, appSwitcherKeys.count)
    }

    func testFooterHintsWrapIntoEvenLines() {
        func lines(_ widths: [CGFloat], maxWidth: CGFloat) -> [Range<Int>] {
            AppSwitcherLayout.wrappedLines(itemWidths: widths, spacing: 10, maxWidth: maxWidth)
        }
        let widths: [CGFloat] = [80, 120, 100, 70, 60]
        // Everything fits on one line: 430 of items plus 40 of spacing
        assertEquals(lines(widths, maxWidth: 470), [0 ..< 5])
        // One point short. Filling the first line would strand the last item, so the lines are evened out
        assertEquals(lines(widths, maxWidth: 469), [0 ..< 2, 2 ..< 5])
        assertEquals(lines(widths, maxWidth: 260), [0 ..< 2, 2 ..< 5])
        assertEquals(lines(widths, maxWidth: 240), [0 ..< 2, 2 ..< 4, 4 ..< 5])
        // An item wider than the row still gets a line
        assertEquals(lines(widths, maxWidth: 50), [0 ..< 1, 1 ..< 2, 2 ..< 3, 3 ..< 4, 4 ..< 5])
        assertEquals(lines([], maxWidth: 100), [])
    }

    func testAppAccessibilityLabelCountsWindows() {
        assertEquals(group(pid: 1, windows: [10]).accessibilityLabel(showingWorkspaces: false), "App 1, 1 window")
        assertEquals(group(pid: 3, windows: [30, 31]).accessibilityLabel(showingWorkspaces: false), "App 3, 2 windows")
    }

    func testWorkspacesShowOnlyWhenTheListSpansMoreThanOne() {
        let oneWorkspace = AppSwitcherState(groups: threeApps(), selectedAppIndex: 0, pointerLocation: { .zero })
        assertTrue(!oneWorkspace.showsWorkspaces)

        let spread = group(pid: 4, windows: [40, 41, 42], workspaces: ["Z", "3", "Z"])
        let state = AppSwitcherState(groups: threeApps() + [spread], selectedAppIndex: 0, pointerLocation: { .zero })
        assertTrue(state.showsWorkspaces)
        assertEquals(spread.workspaces, ["Z", "3"])
        assertEquals(spread.accessibilityLabel(showingWorkspaces: true), "App 4, 3 windows, workspaces Z, 3")
        assertEquals(group(pid: 1, windows: [10]).accessibilityLabel(showingWorkspaces: true), "App 1, 1 window, workspace 1")
    }

    func testWorkspaceLabelsKeepTheSwitcherSize() {
        _ = NSApplication.shared
        for size in AppSwitcherSize.allCases {
            let layout = AppSwitcherLayout(size: size)
            func fittingSize(_ groups: [AppGroup]) -> CGSize {
                let state = AppSwitcherState(groups: groups, selectedAppIndex: 0, pointerLocation: { .zero })
                return NSHostingView(rootView: AppSwitcherContent(state: state, width: 600, layout: layout)).fittingSize
            }
            let labeled = [group(pid: 1, windows: [10, 11], workspaces: ["3", "Z"]), group(pid: 2, windows: [20], workspaces: ["Z"])]
            let unlabeled = [group(pid: 1, windows: [10, 11]), group(pid: 2, windows: [20])]
            assertEquals(fittingSize(labeled), fittingSize(unlabeled))
        }
    }

    /// Close a window the way the panel does once the close is confirmed
    private func confirmClose(_ windowId: UInt32, in state: AppSwitcherState) async throws {
        let closed = try await state.closeWindowAfterConfirmation(windowId: windowId) { true }
        assertTrue(closed)
    }

    private func threeApps() -> [AppGroup] {
        [group(pid: 1, windows: [10, 11]), group(pid: 2, windows: [20]), group(pid: 3, windows: [30, 31])]
    }

    private func group(pid: Int32, windows: [UInt32], workspaces: [String]? = nil) -> AppGroup {
        AppGroup(
            id: pid,
            pid: pid,
            name: "App \(pid)",
            icon: NSImage(),
            windows: windows.enumerated().map { index, windowId in
                AppGroupWindow(id: windowId, windowId: windowId, title: "Window \(windowId)", workspace: workspaces?[index] ?? "1")
            },
        )
    }
}
