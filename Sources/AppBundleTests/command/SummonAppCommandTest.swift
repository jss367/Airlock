@testable import AppBundle
import Common
import XCTest

@MainActor
final class SummonAppCommandTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testParseMissingAppName() {
        assertEquals(
            parseCommand("summon-app").errorOrNil,
            "ERROR: Argument '<app-name>' is mandatory",
        )
    }

    func testParseWithAppName() {
        var expected = SummonAppCmdArgs(rawArgs: [])
        expected.appName = .initialized("Spotify")
        testParseCommandSucc("summon-app Spotify", expected)
    }

    func testParseWithQuotedAppName() {
        var expected = SummonAppCmdArgs(rawArgs: [])
        expected.appName = .initialized("Spotify")
        testParseCommandSucc("summon-app \"Spotify\"", expected)
    }

    func testParseBringHereAndRejectConflictingNewWindowFlags() {
        var expected = SummonAppCmdArgs(rawArgs: [])
        expected.appName = .initialized("Example App")
        expected.bringHere = true
        testParseCommandSucc("summon-app --bring-here \"Example App\"", expected)
        for flag in ["--new-window", "--new-window-if-absent"] {
            assertEquals(parseCommand("summon-app --bring-here \(flag) Terminal").errorOrNil,
                         "ERROR: Conflicting options: --bring-here, \(flag)")
        }
    }

    func testParseWithNewWindowFlag() {
        var expected = SummonAppCmdArgs(rawArgs: [])
        expected.appName = .initialized("Terminal")
        expected.newWindow = true
        testParseCommandSucc("summon-app --new-window Terminal", expected)
    }

    func testParseWithNewWindowIfAbsentFlag() {
        var expected = SummonAppCmdArgs(rawArgs: [])
        expected.appName = .initialized("Visual Studio Code")
        expected.newWindowIfAbsent = true
        testParseCommandSucc("summon-app --new-window-if-absent \"Visual Studio Code\"", expected)
    }

    func testParseRejectsBothNewWindowFlags() {
        assertEquals(
            parseCommand("summon-app --new-window --new-window-if-absent Terminal").errorOrNil,
            "ERROR: Conflicting options: --new-window, --new-window-if-absent",
        )
    }

    func testParseNewWindowDefaultFalse() {
        var expected = SummonAppCmdArgs(rawArgs: [])
        expected.appName = .initialized("Safari")
        expected.newWindow = false
        testParseCommandSucc("summon-app Safari", expected)
    }

    func testParseCommandReturnsSummonAppCommand() {
        let parsed = parseCommand("summon-app Finder")
        switch parsed {
            case .cmd(let command):
                XCTAssertTrue(command is SummonAppCommand)
            case .help:
                XCTFail("Expected command, got help")
            case .failure(let msg):
                XCTFail("Expected command, got failure: \(msg)")
        }
    }

    func testFindAppFallsBackToRunningApps() {
        let finder = InstalledAppInfo(
            name: "Finder",
            bundleIdentifier: "com.apple.finder",
            url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
        )
        assertEquals(findApp(named: "finder", installed: [], running: [finder]), finder)
        assertEquals(findApp(named: "Safari", installed: [], running: [finder]), nil)
    }

    func testFindAppPrefersInstalledApps() {
        let installed = InstalledAppInfo(name: "Foo", bundleIdentifier: "foo", url: URL(fileURLWithPath: "/Applications/Foo.app"))
        let running = InstalledAppInfo(name: "Foo", bundleIdentifier: "foo", url: URL(fileURLWithPath: "/tmp/Foo.app"))
        assertEquals(findApp(named: "Foo", installed: [installed], running: [running]), installed)
    }

    func testNewWindowMenuTitles() {
        assertEquals(newWindowMenuTitles(appName: "Finder"), ["New Window", "New Finder Window"])
    }
}
