import Common
import TOMLKit

/// The `[links]` table. It matters once Airlock is the default web browser: macOS then hands every
/// clicked link to Airlock, which passes it on to the real browser on the focused workspace.
struct LinksSettings: ConvenienceCopyable, Equatable, Sendable {
    /// Bundle id of the browser that opens the links. Unset: the first other installed browser
    var browser: String? = nil
    /// Arguments that make the browser open a link in a new window. Unset: `--new-window` for
    /// Chromium browsers and nothing for the rest. Empty: never ask for a new window
    var newWindowArgs: [String]? = nil

    static let `default` = LinksSettings()
}

private let linksParser: [String: any ParserProtocol<LinksSettings>] = [
    "browser": Parser(\.browser) { parseString($0, $1).map(Optional.some) },
    "new-window-args": Parser(\.newWindowArgs) { parseStringArray($0, $1).map(Optional.some) },
]

func parseLinks(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace, _ errors: inout [TomlParseError]) -> LinksSettings {
    parseTable(raw, .default, linksParser, backtrace, &errors)
}

private func parseStringArray(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace) -> ParsedToml<[String]> {
    parseTomlArray(raw, backtrace).flatMap { array in
        array.enumerated().mapAllOrFailure { index, element in parseString(element, backtrace + .index(index)) }
    }
}

/// Chromium browsers hand `--new-window <url>` to the running instance. Matches the release
/// channels too, such as `com.google.Chrome.beta`
private let chromiumBundleIds = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi"]

extension LinksSettings {
    /// The arguments to start `browserBundleId` with so the link opens in a new window, or nil when
    /// Airlock doesn't know how to ask this browser for one
    func newWindowArgs(browserBundleId: String) -> [String]? {
        if let newWindowArgs { return newWindowArgs.isEmpty ? nil : newWindowArgs }
        let isChromium = chromiumBundleIds.contains { browserBundleId == $0 || browserBundleId.hasPrefix($0 + ".") }
        return isChromium ? ["--new-window"] : nil
    }
}
