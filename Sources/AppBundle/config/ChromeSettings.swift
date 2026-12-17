import Common
import TOMLKit

struct ChromeProfile: ConvenienceCopyable, Equatable, Sendable {
    var directory = ""
    var label = ""

    static func validDirectory(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    func matches(title: String) -> Bool {
        title.hasSuffix(" - Google Chrome - " + label)
    }

    var launchArguments: [String] {
        ["--profile-directory=" + directory, "--new-window", "chrome://newtab/"]
    }
}

enum ChromeProfileSelector: Equatable, Sendable {
    case email(String)
    case explicit(ChromeProfile)
}

struct ChromeSettings: ConvenienceCopyable, Sendable {
    var defaultProfile = ""
    var profiles: [String: ChromeProfileSelector] = [:]
    var workspaces: [String: String] = [:]

    func profileName(workspace: String, override: String?) -> String {
        override ?? workspaces[workspace] ?? defaultProfile
    }
}

private let chromeParser: [String: any ParserProtocol<ChromeSettings>] = [
    "default": Parser(\.defaultProfile, parseString),
    "profiles": Parser(\.profiles, parseChromeProfiles),
    "workspaces": Parser(\.workspaces, parseWorkspaceStrings),
]

private let profileParser: [String: any ParserProtocol<ChromeProfile>] = [
    "directory": Parser(\.directory, parseString),
    "label": Parser(\.label, parseString),
]

private func parseChromeProfiles(_ raw: TOMLValueConvertible, _ path: TomlBacktrace, _ errors: inout [TomlParseError]) -> [String: ChromeProfileSelector] {
    guard let table = raw.table else {
        errors.append(.semantic(path, "Expected a table of Chrome profiles"))
        return [:]
    }
    var profiles: [String: ChromeProfileSelector] = [:]
    for (name, value) in table {
        let entry = path + .key(name)
        if let fields = value.table, let rawEmail = fields["email"] {
            guard !name.isEmpty, fields.count == 1 else {
                errors.append(.semantic(entry, "Specify a profile name and use email alone, without directory or label"))
                continue
            }
            guard let email = rawEmail.string?.lowercased(), email.wholeMatch(of: /[^@\s]+@[^@\s]+/) != nil else {
                errors.append(.semantic(entry + .key("email"), "Expected a Chrome profile email address"))
                continue
            }
            if profiles.values.contains(.email(email)) {
                errors.append(.semantic(entry, "Each profile needs a distinct email address"))
            } else {
                profiles[name] = .email(email)
            }
            continue
        }
        let profile = parseTable(value, ChromeProfile(), profileParser, entry, &errors)
        let directory = profile.directory
        if name.isEmpty || profile.label.isEmpty || !ChromeProfile.validDirectory(directory) {
            errors.append(.semantic(entry, "Specify a profile name, a window label and a directory name without a path"))
        } else if profiles.values.contains(where: {
            guard case .explicit(let other) = $0 else { return false }
            return other.label == profile.label || other.directory == directory
        }) {
            errors.append(.semantic(entry, "Each profile needs a distinct window label and directory"))
        } else {
            profiles[name] = .explicit(profile)
        }
    }
    return profiles
}

func parseChrome(_ raw: TOMLValueConvertible, _ path: TomlBacktrace, _ errors: inout [TomlParseError]) -> ChromeSettings {
    let settings = parseTable(raw, ChromeSettings(), chromeParser, path, &errors)
    if settings.profiles[settings.defaultProfile] == nil {
        errors.append(.semantic(path + .key("default"), "Choose a default profile defined in [chrome.profiles]"))
    }
    for (workspace, name) in settings.workspaces where settings.profiles[name] == nil {
        errors.append(.semantic(path + .key("workspaces") + .key(workspace), "Unknown Chrome profile '\(name)'"))
    }
    return settings
}
