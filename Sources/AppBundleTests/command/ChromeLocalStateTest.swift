@testable import AppBundle
import XCTest

@MainActor
final class ChromeLocalStateTest: XCTestCase {
    private let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
    private let email = "work@example.org"

    override func setUp() async throws {
        for directory in ["Default", "Profile 1", "Profile 4"] {
            let folder = root.appending(component: directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appending(path: "Preferences"))
        }
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: root)
    }

    private func writeProfiles(_ entries: String) throws {
        try Data(#"{"profile":{"info_cache":{\#(entries)}}}"#.utf8).write(to: root.appending(path: "Local State"))
    }

    func testPickerAcceptsOnlyTheChromeFolder() {
        let folder = ChromeLocalState.chromeDirectory
        XCTAssertTrue(ChromeProfileAccess.isChromeDirectory(folder))
        XCTAssertFalse(ChromeProfileAccess.isChromeDirectory(folder.deletingLastPathComponent()))
        XCTAssertFalse(ChromeProfileAccess.isChromeDirectory(folder.appending(component: "Profile 1")))
        XCTAssertFalse(ChromeProfileAccess.isChromeDirectory(root))
    }

    func testResolveAgainAfterProfileMovesAndChangesName() async throws {
        try writeProfiles("""
            "Profile 1": {"name":"Work","user_name":"WORK@example.org","gaia_given_name":"Sam"}
            """)
        let first = try await ChromeLocalState.resolve(email: email, root: root)
        XCTAssertEqual(first, ChromeProfile(directory: "Profile 1", label: "Sam (Work)"))
        try writeProfiles("""
            "Default": {"name":"Sam","user_name":"home@example.org","gaia_given_name":"Sam"},
            "Profile 1": {"name":"Your Chrome","user_name":""},
            "Profile 4": {"name":"Office","user_name":"work@example.org","gaia_given_name":"Sam","gaia_name":"Sam Brown"}
            """)
        let updated = try await ChromeLocalState.resolve(email: email, root: root)
        XCTAssertEqual(updated.launchArguments.first, "--profile-directory=Profile 4")
        XCTAssertTrue(updated.matches(title: "Inbox - Google Chrome - Sam (Office)"))
        XCTAssertFalse(updated.matches(title: "Inbox - Google Chrome - Sam"))
        let home = try await ChromeLocalState.resolve(email: "home@example.org", root: root)
        XCTAssertEqual(home, ChromeProfile(directory: "Default", label: "Sam"))
    }

    func testChromeDisplayNames() async throws {
        let entry = #""Default":{"name":"Person 1","is_using_default_name":true,"user_name":"work@example.org","gaia_name":"Sam Brown"}"#
        try writeProfiles(entry)
        let single = try await ChromeLocalState.resolve(email: email, root: root)
        XCTAssertEqual(single.label, "Sam Brown")
        try writeProfiles(entry + #","Profile 1":{"name":"Sam Brown","gaia_name":"Sam Brown"}"#)
        let shared = try await ChromeLocalState.resolve(email: email, root: root)
        XCTAssertEqual(shared.label, "Sam Brown (Person 1)")
        try writeProfiles("""
            "Default":{"name":"Person 1","enterprise_label":"Company","user_name":"work@example.org",
                       "is_using_default_name":true,"gaia_given_name":"Sam"}
            """)
        let managed = try await ChromeLocalState.resolve(email: email, root: root)
        XCTAssertEqual(managed.label, "Sam (Company)")
    }

    func testRejectsMissingAmbiguousAndInvalidProfiles() async throws {
        let entry = #"{"name":"Office","user_name":"work@example.org"}"#
        let cases: [(String, ChromeLocalState.LookupError)] = [
            ("malformed", .unreadable),
            (#""Default":{"name":"Your Chrome"}"#, .missing),
            (#""Default":\#(entry),"Profile 1":\#(entry)"#, .multiple),
            (#""Default":\#(entry),"Profile 1":{"name":"Office"}"#, .ambiguousLabel),
            (#""../Default":\#(entry)"#, .invalid),
            (#""Profile 9":\#(entry)"#, .invalid),
        ]
        for (entries, expected) in cases {
            try writeProfiles(entries)
            do {
                _ = try await ChromeLocalState.resolve(email: email, root: root)
                XCTFail("Unexpected match for \(entries)")
            } catch {
                XCTAssertEqual(error, expected)
            }
        }
    }
}
