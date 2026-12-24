import Common
import SwiftUI
import TOMLKit

enum AppBehavior: String, Sendable {
    case bring
    case visit
    case project = "follow-project"
    case newWindow = "new-window-if-absent"
}

private func preferenceMap<T>(_ raw: TOMLValueConvertible, _ path: TomlBacktrace, _ errors: inout [TomlParseError],
                              convert: (String, String) -> T?) -> [String: T]
{
    guard let table = raw.table else {
        errors.append(.semantic(path, "Expected a table"))
        return [:]
    }
    var result: [String: T] = [:]
    for (key, value) in table {
        guard !key.isEmpty, let string = value.string, !string.isEmpty, let item = convert(key, string) else {
            errors.append(.semantic(path + .key(key), "Invalid name or value"))
            continue
        }
        result[key] = item
    }
    return result
}

func parseAppBehavior(_ raw: TOMLValueConvertible, _ path: TomlBacktrace, _ errors: inout [TomlParseError]) -> [String: AppBehavior] {
    preferenceMap(raw, path, &errors) { _, value in AppBehavior(rawValue: value) }
}

func parseAppWorkspaces(_ raw: TOMLValueConvertible, _ path: TomlBacktrace, _ errors: inout [TomlParseError]) -> [String: String] {
    preferenceMap(raw, path, &errors) { _, value in
        if case .success = WorkspaceName.parse(value) { return value }
        return nil
    }
}

func parseWorkspaceStrings(_ raw: TOMLValueConvertible, _ path: TomlBacktrace, _ errors: inout [TomlParseError]) -> [String: String] {
    preferenceMap(raw, path, &errors) { key, value in
        if case .success = WorkspaceName.parse(key) { return value }
        return nil
    }
}

func parseWorkspaceNicknames(_ raw: TOMLValueConvertible, _ path: TomlBacktrace, _ errors: inout [TomlParseError]) -> [String: String] {
    let nicknames = parseWorkspaceStrings(raw, path, &errors).mapValues { $0.trimmingCharacters(in: .whitespaces) }
    for (key, value) in nicknames where value.isEmpty || value.contains(where: \.isNewline) {
        errors.append(.semantic(path + .key(key), "Use a nonempty, single-line nickname"))
    }
    return nicknames
}

let hintCharacters = "abcdefghijklmnopqrstuvwxyz0123456789"

func parseWorkspaceHints(_ raw: TOMLValueConvertible, _ path: TomlBacktrace, _ errors: inout [TomlParseError]) -> [String: String] {
    let hints = parseWorkspaceStrings(raw, path, &errors).mapValues { $0.lowercased() }
    if Set(hints.values).count != hints.count || hints.values.contains(where: {
        $0.count != 1 || !hintCharacters.contains($0) || $0 == "x"
    }) {
        errors.append(.semantic(path, "Use unique single letters or digits. X starts window hints."))
    }
    return hints
}

func parseWorkspaceColors(_ raw: TOMLValueConvertible, _ path: TomlBacktrace, _ errors: inout [TomlParseError]) -> [String: String] {
    let colors = parseWorkspaceStrings(raw, path, &errors)
    for (key, value) in colors where workspaceColor(value) == nil {
        errors.append(.semantic(path + .key(key), "Use a color like #3478F6"))
    }
    return colors
}

func workspaceColor(_ value: String?) -> Color? {
    guard let value, value.count == 7, value.hasPrefix("#"), let rgb = UInt32(value.dropFirst(), radix: 16) else { return nil }
    return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
}

@MainActor
func workspaceLabel(_ name: String) -> Text {
    let icon = config.workspaceIcons[name].map { $0 + " " } ?? ""
    let label = Text(verbatim: icon + name)
    if let color = workspaceColor(config.workspaceColors[name]) { return label.foregroundStyle(color) }
    return label
}

/// The overview and Quick Switcher have room for nicknames. Compact labels keep the workspace name alone.
struct WorkspaceDisplayName: Hashable {
    let name: String
    let nickname: String?

    /// Keep the word intact for VoiceOver and window subtitles.
    var fullName: String {
        nickname.map { "\(name) (\($0))" } ?? name
    }

    var suffix: String {
        guard let nickname else { return "" }
        if name.count == 1, name.first?.isLetter == true, nickname.prefix(1).lowercased() == name.lowercased() {
            return "(\(nickname.dropFirst()))"
        }
        return " (\(nickname))"
    }

    @MainActor var label: Text {
        let base = workspaceLabel(name)
        guard nickname != nil else { return base }
        return Text("\(base.bold())\(Text(verbatim: suffix).foregroundStyle(.secondary))")
    }
}

extension Config {
    func workspaceDisplayName(_ name: String) -> WorkspaceDisplayName {
        let nickname = workspaceNicknames[name]?.takeIf { $0.caseInsensitiveCompare(name) != .orderedSame }
        return WorkspaceDisplayName(name: name, nickname: nickname)
    }
}
