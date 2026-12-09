@testable import AppBundle
import Common
import XCTest

/// As the default web browser, Airlock decides where a clicked link opens. The browser in these
/// tests is `TestApp.other`. Window 1 belongs to another app and is focused on workspace "focused".
@MainActor
final class OpenLinkTest: XCTestCase {
    private let browser = TestApp.other.rawAppBundleId!
    private var focused: Workspace!
    private var other: Workspace!

    override func setUp() async throws {
        setUpWorkspacesForTests()
        focused = Workspace.get(byName: "focused")
        other = Workspace.get(byName: "other")
        check(TestWindow.new(id: 1, parent: focused.rootTilingContainer).focusWindow())
    }

    override func tearDown() async throws {
        sessionCoordinator.setEnabled(true)
    }

    func testBrowserWindowHereTakesTheLinkAsATab() {
        let here = TestWindow.new(id: 2, parent: focused.rootTilingContainer, app: .other)
        _ = TestWindow.new(id: 3, parent: other.rootTilingContainer, app: .other)
        assertEquals(linkOpenAction(browserBundleId: browser, canOpenNewWindow: true), .tab(here))
    }

    func testMostRecentlyFocusedBrowserWindowHereTakesTheLink() {
        let older = TestWindow.new(id: 2, parent: focused.rootTilingContainer, app: .other)
        let newer = TestWindow.new(id: 3, parent: focused, app: .other)
        check(older.focusWindow())
        check(newer.focusWindow())
        check(Window.get(byId: 1)!.focusWindow())
        assertEquals(linkOpenAction(browserBundleId: browser, canOpenNewWindow: true), .tab(newer))
    }

    /// The case that used to pull the user to the browser's workspace
    func testBrowserOnlyOnAnotherWorkspaceGetsANewWindow() {
        _ = TestWindow.new(id: 2, parent: other.rootTilingContainer, app: .other)
        assertEquals(linkOpenAction(browserBundleId: browser, canOpenNewWindow: true), .newWindow(pid: TestApp.other.pid))
    }

    func testBrowserThatCantBeAskedForANewWindowChoosesItself() {
        _ = TestWindow.new(id: 2, parent: other.rootTilingContainer, app: .other)
        assertEquals(linkOpenAction(browserBundleId: browser, canOpenNewWindow: false), .forward)
    }

    /// A browser with no windows opens one itself, and Airlock detects it on the focused workspace
    func testBrowserWithoutWindowsChoosesItself() {
        assertEquals(linkOpenAction(browserBundleId: browser, canOpenNewWindow: true), .forward)
    }

    func testBrowserWindowOnASharedWorkspaceIsHere() {
        config.sharedWorkspaces = ["shared"]
        let onShared = TestWindow.new(id: 2, parent: Workspace.get(byName: "shared").rootTilingContainer, app: .other)
        assertEquals(linkOpenAction(browserBundleId: browser, canOpenNewWindow: true), .tab(onShared))
    }

    /// Focusing a window of an app hidden with cmd-h would unhide it
    func testHiddenBrowserWindowHereDoesNotTakeTheLink() {
        let hidden = TestWindow.new(id: 2, parent: focused.rootTilingContainer, app: .other)
        hidden.isMacosAppHiddenForTests = true
        _ = TestWindow.new(id: 3, parent: other.rootTilingContainer, app: .other)
        assertEquals(linkOpenAction(browserBundleId: browser, canOpenNewWindow: true), .newWindow(pid: TestApp.other.pid))
    }

    func testLinkIsHandedOverUntouchedWithoutWindowManagement() {
        _ = TestWindow.new(id: 2, parent: other.rootTilingContainer, app: .other)
        config.enableWindowManagement = false
        assertEquals(linkOpenAction(browserBundleId: browser, canOpenNewWindow: true), .forward)
    }

    func testLinkIsHandedOverUntouchedWhilePaused() {
        _ = TestWindow.new(id: 2, parent: focused.rootTilingContainer, app: .other)
        sessionCoordinator.setEnabled(false)
        assertEquals(linkOpenAction(browserBundleId: browser, canOpenNewWindow: true), .forward)
    }

    func testConfiguredBrowserWinsAndAirlockIsNeverTheFallback() {
        let chrome = LinkBrowser(bundleId: "com.google.Chrome", url: URL(filePath: "/Applications/Google Chrome.app"))
        let safari = LinkBrowser(bundleId: "com.apple.Safari", url: URL(filePath: "/Applications/Safari.app"))
        let airlock = LinkBrowser(bundleId: "dev.airlock", url: URL(filePath: "/Applications/Airlock.app"))
        let airlockDebug = LinkBrowser(bundleId: "dev.airlock.debug", url: URL(filePath: "/tmp/Airlock-Debug.app"))
        assertEquals(pickLinkBrowser(configured: chrome, installed: [airlock, safari]), chrome)
        assertEquals(pickLinkBrowser(configured: nil, installed: [airlock, airlockDebug, safari, chrome]), safari)
        assertEquals(pickLinkBrowser(configured: nil, installed: [airlock, airlockDebug]), nil)
        // A configured Airlock would send the link back here forever
        assertEquals(pickLinkBrowser(configured: airlock, installed: [airlock, safari]), safari)
        assertEquals(pickLinkBrowser(configured: airlockDebug, installed: [safari]), safari)
        assertEquals(pickLinkBrowser(configured: airlock, installed: [airlock]), nil)
    }
}
