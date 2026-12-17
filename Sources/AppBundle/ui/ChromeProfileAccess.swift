import AppKit

/// macOS protects other apps' browser data. Keep the user's folder grant on this Mac
/// so it survives both Airlock restarts and Chrome replacing its Local State file.
@MainActor
enum ChromeProfileAccess {
    private static let bookmarkKey = "chrome-profile-directory-bookmark"
    private static var picking = false

    static func resolve(email: String) async throws(ChromeLocalState.LookupError) -> ChromeProfile {
        let saved = savedFolder()
        let scoped = saved?.startAccessingSecurityScopedResource() == true
        defer { if scoped { saved?.stopAccessingSecurityScopedResource() } }
        // macOS 27 reports a blocked data access attempt if we probe before the user selects the folder.
        if #available(macOS 27, *), !scoped {
            return try await requestAccess(email: email)
        }
        do {
            return try await ChromeLocalState.resolve(email: email, root: saved ?? ChromeLocalState.chromeDirectory)
        } catch {
            guard error == .permission else { throw error }
            return try await requestAccess(email: email)
        }
    }

    private static func requestAccess(email: String) async throws(ChromeLocalState.LookupError) -> ChromeProfile {
        guard let folder = await chooseFolder() else { throw .permission }
        saveFolder(folder)
        return try await ChromeLocalState.resolve(email: email, root: folder)
    }

    private static func savedFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
            isChromeDirectory(url) else { return nil }
        if stale { saveFolder(url) }
        return url
    }

    private static func saveFolder(_ url: URL) {
        if let data = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) {
            UserDefaults.standard.set(data, forKey: bookmarkKey)
        }
    }

    static func isChromeDirectory(_ url: URL) -> Bool {
        url.standardizedFileURL.path == ChromeLocalState.chromeDirectory.standardizedFileURL.path
    }

    private static func chooseFolder() async -> URL? {
        guard !picking else { return nil }
        picking = true
        defer { picking = false }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = ChromeLocalState.chromeDirectory
        panel.message = "Allow Airlock to read the Chrome folder to match the email addresses in your settings to local Chrome profiles."
        panel.prompt = "Choose Chrome Folder"
        NSApp.activate()
        guard await panel.begin() == .OK, let url = panel.url, isChromeDirectory(url) else { return nil }
        return url
    }
}
