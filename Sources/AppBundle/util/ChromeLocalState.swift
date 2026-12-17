import Foundation

/// Only read the fields used to select a local profile and recognize its windows.
struct ChromeLocalState: Decodable {
    private struct Profiles: Decodable {
        let infoCache: [String: Entry]
    }

    private struct Entry: Decodable {
        let userName: String?
        let name: String
        let gaiaGivenName: String?
        let gaiaName: String?
        let enterpriseLabel: String?
        let isUsingDefaultName: Bool?

        var accountName: String {
            if let gaiaGivenName, !gaiaGivenName.isEmpty { return gaiaGivenName }
            return gaiaName ?? ""
        }

        var localName: String {
            if let enterpriseLabel, !enterpriseLabel.isEmpty { return enterpriseLabel }
            return name
        }

        var namesMatch: Bool { accountName.caseInsensitiveCompare(localName) == .orderedSame }
    }

    private let profile: Profiles

    enum LookupError: LocalizedError {
        case permission, unreadable, missing, multiple, invalid, ambiguousLabel

        var errorDescription: String? {
            switch self {
                case .permission: "Allow Airlock to read the Google Chrome folder or configure directory and label instead."
                case .unreadable: "Could not read Google Chrome's Local State file."
                case .missing: "Sign in to a Chrome profile with the configured email address on this Mac."
                case .multiple: "Multiple Chrome profiles use this email address. Configure directory and label instead."
                case .invalid: "The local Chrome profile has no usable directory or window label."
                case .ambiguousLabel: "Multiple Chrome profiles share a window label. Give them distinct names in Chrome."
            }
        }
    }

    static let chromeDirectory = URL.applicationSupportDirectory.appending(path: "Google/Chrome", directoryHint: .isDirectory)

    /// Read on demand so Chrome can rename or recreate a profile without an Airlock config reload.
    @concurrent
    static func resolve(
        email: String,
        root: URL,
    ) async throws(LookupError) -> ChromeProfile {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data: Data
        do {
            data = try Data(contentsOf: root.appending(path: "Local State"))
        } catch CocoaError.fileReadNoPermission {
            throw .permission
        } catch {
            throw .unreadable
        }
        guard let state = try? decoder.decode(Self.self, from: data) else { throw .unreadable }
        let entries = state.profile.infoCache
        let matches = entries.filter { $0.value.userName?.caseInsensitiveCompare(email) == .orderedSame }
        guard let (directory, _) = matches.first else { throw .missing }
        guard matches.count == 1 else { throw .multiple }
        guard ChromeProfile.validDirectory(directory),
              FileManager.default.fileExists(atPath: root.appending(component: directory).appending(path: "Preferences").path)
        else { throw .invalid }
        let label = state.windowLabel(for: directory)
        guard !label.isEmpty else { throw .invalid }
        guard !entries.keys.contains(where: { $0 != directory && state.windowLabel(for: $0) == label }) else {
            throw .ambiguousLabel
        }
        return ChromeProfile(directory: directory, label: label)
    }

    // Mirrors Chromium's ProfileAttributesEntry::GetName. Default names like "Person 1"
    // only appear when needed to distinguish accounts with the same display name.
    private func windowLabel(for directory: String) -> String {
        guard let entry = profile.infoCache[directory] else { return "" }
        let account = entry.accountName
        if account.isEmpty { return entry.localName }
        if entry.namesMatch || entry.localName.isEmpty { return account }
        if entry.isUsingDefaultName == true && (entry.enterpriseLabel ?? "").isEmpty {
            let needsName = profile.infoCache.contains { key, other in
                key != directory && other.accountName == account && (other.namesMatch || other.isUsingDefaultName == true)
            }
            if !needsName { return account }
        }
        return "\(account) (\(entry.localName))"
    }
}
