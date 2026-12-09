@testable import AppBundle
import Common
import XCTest

@MainActor
final class LinksConfigTest: XCTestCase {
    func testDefaults() {
        let (config, errors) = parseConfig("")
        assertEquals(errors.descriptions, [])
        assertEquals(config.links, .default)
        assertEquals(config.links.browser, nil)
    }

    func testBrowserAndArgumentsAreRead() {
        let (config, errors) = parseConfig("""
            [links]
                browser = 'com.google.Chrome'
                new-window-args = ['--new-window', '--profile-directory=Default']
            """)
        assertEquals(errors.descriptions, [])
        assertEquals(config.links.browser, "com.google.Chrome")
        assertEquals(config.links.newWindowArgs(browserBundleId: "com.google.Chrome"), ["--new-window", "--profile-directory=Default"])
    }

    func testChromiumBrowsersGetNewWindowByDefault() {
        let links = LinksSettings.default
        assertEquals(links.newWindowArgs(browserBundleId: "com.google.Chrome"), ["--new-window"])
        assertEquals(links.newWindowArgs(browserBundleId: "com.google.Chrome.beta"), ["--new-window"])
        assertEquals(links.newWindowArgs(browserBundleId: "com.brave.Browser"), ["--new-window"])
        assertEquals(links.newWindowArgs(browserBundleId: "com.apple.Safari"), nil)
        assertEquals(links.newWindowArgs(browserBundleId: "com.google.ChromeRemoteDesktop"), nil)
    }

    /// The config can teach Airlock a browser it doesn't know, or switch new windows off
    func testConfiguredArgumentsReplaceTheDefault() {
        var links = LinksSettings.default
        links.newWindowArgs = ["-new-window"]
        assertEquals(links.newWindowArgs(browserBundleId: "com.apple.Safari"), ["-new-window"])
        links.newWindowArgs = []
        assertEquals(links.newWindowArgs(browserBundleId: "com.google.Chrome"), nil)
    }

    func testWrongTypesAreErrors() {
        let (_, errors) = parseConfig("""
            [links]
                browser = 1
                new-window-args = ['--new-window', 2]
                tabs = true
            """)
        assertEquals(errors.count, 3)
    }
}
