@testable import AppBundle
import Common
import XCTest

@MainActor
final class SummonChromeCommandTest: XCTestCase {
    private let chrome = TestApp(pid: 2, bundleId: "com.google.Chrome")
    private let work = ChromeProfile(directory: "Profile 1", label: "Personal (Work)")
    private let settings = """
        [chrome]
        default = 'personal'
        [chrome.profiles]
        personal = { directory = 'Default', label = 'Personal' }
        work = { directory = 'Profile 1', label = 'Personal (Work)' }
        [chrome.workspaces]
        Office = 'work'
        2 = 'work'
        """

    override func setUp() async throws {
        setUpWorkspacesForTests()
        pendingChromeWindow = nil
    }

    func testBindingsAndWorkspaceRename() {
        let toml = settings + """

            [mode.main.binding]
            option-c = 'summon-chrome'
            option-h = 'summon-chrome --profile personal'
            """
        let (parsed, errors) = parseConfig(toml)
        XCTAssertEqual(errors, [])
        let prefs = parsed.chrome
        XCTAssertEqual(prefs.profileName(workspace: "2", override: nil), "work")
        XCTAssertEqual(prefs.profileName(workspace: "Other", override: nil), "personal")
        XCTAssertEqual(prefs.profileName(workspace: "Office", override: "personal"), "personal")
        XCTAssertEqual(prefs.profiles["work"], .explicit(work))
        XCTAssertEqual(work.launchArguments, ["--profile-directory=Profile 1", "--new-window", "chrome://newtab/"])
        XCTAssertTrue(configStillReferences(parsed, workspace: "Office"))
        let renamed = parseConfig(renameWorkspaceInConfig(toml, from: "Office", to: "Studio"))
        XCTAssertEqual(renamed.errors, [])
        XCTAssertFalse(configStillReferences(renamed.config, workspace: "Office"))
        XCTAssertEqual(renamed.config.chrome.workspaces["Studio"], "work")
        var expected = SummonChromeCmdArgs(rawArgs: [])
        testParseCommandSucc("summon-chrome", expected)
        expected.profile = "personal"
        testParseCommandSucc("summon-chrome --profile personal", expected)
        XCTAssertNotNil(parseCommand("summon-chrome --profile").errorOrNil)
    }

    func testLocalHostnameOverridesOnlyListedWorkspaces() {
        let (parsed, errors) = parseConfig(settings + """

            1 = 'work'
            [chrome.workspaces-by-host.Home-Mac]
            1 = 'personal'
            [chrome.workspaces-by-host.Office-Mac]
            Other = 'work'
            """)
        XCTAssertEqual(errors, [])
        let prefs = parsed.chrome
        XCTAssertEqual(prefs.profileName(workspace: "1", override: nil, localHostName: "HOME-mac"), "personal")
        XCTAssertEqual(prefs.profileName(workspace: "1", override: "work", localHostName: "Home-Mac"), "work")
        XCTAssertEqual(prefs.profileName(workspace: "1", override: nil, localHostName: "Office-Mac"), "work")
        XCTAssertEqual(prefs.profileName(workspace: "1", override: nil, localHostName: "Home-Mac-2"), "work")
        XCTAssertEqual(prefs.profileName(workspace: "1", override: nil, localHostName: nil), "work")
        XCTAssertEqual(prefs.profileName(workspace: "Office", override: nil, localHostName: "Home-Mac"), "work")
        XCTAssertEqual(prefs.profileName(workspace: "Other", override: nil, localHostName: "Home-Mac"), "personal")
        XCTAssertEqual(prefs.profileName(workspace: "Other", override: nil, localHostName: "Office-Mac"), "work")
    }

    func testRenameReachesAllHostsIncludingHostOnlyWorkspaces() {
        let toml = settings + """

            [chrome.workspaces-by-host.Laptop]
            Studio = 'personal'
            [chrome.workspaces-by-host."Other-Mac"]
            Studio = 'work'
            """
        XCTAssertTrue(configStillReferences(parseConfig(toml).config, workspace: "Studio"))
        let (parsed, errors) = parseConfig(renameWorkspaceInConfig(toml, from: "Studio", to: "Desk"))
        XCTAssertEqual(errors, [])
        XCTAssertFalse(configStillReferences(parsed, workspace: "Studio"))
        XCTAssertEqual(parsed.chrome.workspacesByHost, ["laptop": ["Desk": "personal"], "other-mac": ["Desk": "work"]])
    }

    func testValidateAllHostAssignments() {
        let malformed = settings.replacingOccurrences(of: "[chrome]", with: "[chrome]\nworkspaces-by-host = 'Mac'")
        XCTAssertFalse(parseConfig(malformed).errors.isEmpty)
        for invalid in [
            "[chrome.workspaces-by-host.Mac]\n1 = 'missing'",
            "[chrome.workspaces-by-host.Mac]\nnext = 'work'",
            "[chrome.workspaces-by-host.Mac]\n1 = 2",
            "[chrome.workspaces-by-host.Mac]\n[chrome.workspaces-by-host.mac]",
            "[chrome.workspaces-by-host.'Mac.local']",
            "[chrome.workspaces-by-host.'']",
            "[chrome.workspaces-by-host]\nMac = 'work'",
        ] {
            XCTAssertFalse(parseConfig(settings + "\n" + invalid).errors.isEmpty, invalid)
        }
    }

    func testEmailSelectorsCanCoexistWithExplicitProfiles() {
        let prefix = """
            [chrome]
            default = 'home'
            [chrome.profiles]
            home = { email = 'Home@example.org' }

            """
        let (parsed, errors) = parseConfig(prefix + "work = { directory = 'Profile 1', label = 'Work' }")
        XCTAssertEqual(errors, [])
        XCTAssertEqual(parsed.chrome.profiles["home"], .email("home@example.org"))
        for fields in [
            "email = 'HOME@example.org'",
            "email = 'work@example.org', directory = 'Profile 1'",
            "email = 'work@example.org', label = 'Work'",
            "email = ''", "email = 'work'", "email = 2",
        ] {
            XCTAssertFalse(parseConfig(prefix + "work = { \(fields) }").errors.isEmpty, fields)
        }
    }

    func testRejectsUnknownOrAmbiguousProfiles() {
        for invalid in [
            settings + "\nOther = 'unknown'",
            settings.replacingOccurrences(of: "default = 'personal'", with: "default = 'missing'"),
            settings.replacingOccurrences(of: "Profile 1", with: "Default"),
            settings.replacingOccurrences(of: "Profile 1", with: "../Profile 1"),
            settings.replacingOccurrences(of: "Personal (Work)", with: "Personal"),
            settings.replacingOccurrences(of: "label = 'Personal'", with: "title = 'Personal'"),
        ] {
            XCTAssertFalse(parseConfig(invalid).errors.isEmpty, invalid)
        }
    }

    func testUnknownOverrideDoesNotLaunch() async throws {
        config.chrome = parseConfig(settings).config.chrome
        let command = parseCommand("summon-chrome --profile missing").cmdOrDie
        let io = CmdIo(stdin: .emptyStdin)
        let success = try await command.run(.defaultEnv, io)
        XCTAssertFalse(success)
        XCTAssertTrue(io.stderr.joined().contains("missing"))
        XCTAssertNil(pendingChromeWindow)
    }

    func testFocusMostRecentMatchingProfileOnlyOnThisWorkspace() async throws {
        let workspace = focus.workspace
        let other = Workspace.get(byName: "other")
        let title = "Page - Google Chrome - Personal (Work)"
        let older = TestWindow.new(id: 1, parent: workspace, app: chrome)
        let recent = TestWindow.new(id: 2, parent: workspace, app: chrome)
        let elsewhere = TestWindow.new(id: 3, parent: other, app: chrome)
        let wrong = TestWindow.new(id: 4, parent: workspace, app: chrome)
        let unrelated = TestWindow.new(id: 5, parent: workspace)
        for window in [older, recent, elsewhere, unrelated] {
            window.testTitle = title
            window.focusRecency = UInt64(window.windowId)
        }
        wrong.testTitle = title + " - Google Chrome - Personal"
        wrong.focusRecency = 10
        let success = try await summonChrome(work, on: workspace, io: CmdIo(stdin: .emptyStdin)) {
            XCTFail("Should reuse a window")
            return false
        }
        XCTAssertTrue(success)
        XCTAssertTrue(focus.windowOrNil === recent)
        XCTAssertTrue(elsewhere.nodeWorkspace === other)
    }

    func testRepeatedLaunchWaitsForMatchingTitle() async throws {
        let workspace = focus.workspace
        let other = Workspace.get(byName: "other")
        let remote = TestWindow.new(id: 1, parent: other, app: chrome)
        remote.testTitle = "New Tab - Google Chrome - Personal (Work)"
        let wrong = TestWindow.new(id: 2, parent: workspace, app: chrome)
        wrong.testTitle = "New Tab - Google Chrome - Personal"
        var launches = 0
        for _ in 0 ..< 2 {
            _ = try await summonChrome(work, on: workspace, io: CmdIo(stdin: .emptyStdin)) {
                launches += 1
                return true
            }
        }
        XCTAssertEqual(launches, 1)
        let new = TestWindow.new(id: 3, parent: workspace, app: chrome)
        try await focusPendingChromeWindow()
        XCTAssertNotNil(pendingChromeWindow)
        XCTAssertEqual(wrong.raiseCount, 0)
        new.testTitle = remote.testTitle
        try await focusPendingChromeWindow()
        XCTAssertTrue(focus.windowOrNil === new)
        XCTAssertEqual(new.raiseCount, 1)
        XCTAssertNil(pendingChromeWindow)
        XCTAssertTrue(remote.nodeWorkspace === other)
    }

    func testLeavingWorkspaceCancelsPendingFocus() async throws {
        let workspace = focus.workspace
        _ = try await summonChrome(work, on: workspace, io: CmdIo(stdin: .emptyStdin)) { true }
        let other = Workspace.get(byName: "other")
        XCTAssertTrue(other.focusWorkspace())
        let new = TestWindow.new(id: 1, parent: workspace, app: chrome)
        new.testTitle = "New Tab - Google Chrome - Personal (Work)"
        try await focusPendingChromeWindow()
        XCTAssertNil(pendingChromeWindow)
        XCTAssertTrue(focus.workspace === other)
        XCTAssertEqual(new.raiseCount, 0)
    }
}
