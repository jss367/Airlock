import AppKit
import Common
import SwiftUI

struct TemplateMenu: View {
    @ObservedObject private var library = TemplateLibrary.shared

    var body: some View {
        Menu(library.running ? "Opening Workspace…" : "Workspace Templates") {
            Button("New Coding Project…") { newProject() }
            Button("Save Current Workspace…") { saveCurrent() }
            if !library.templates.isEmpty {
                Divider()
                ForEach(library.templates) { template in
                    Menu(template.name) {
                        Button("Create Workspace…") {
                            if let name = ask("Create Workspace", prompt: "Enter the name of an empty workspace.", suggestion: template.name) {
                                start(template, name: name)
                            }
                        }
                        Button("Delete Template…") {
                            let alert = NSAlert()
                            alert.messageText = "Delete “\(template.name)”?"
                            alert.informativeText = "Your open workspaces will stay as they are."
                            alert.addButton(withTitle: "Delete")
                            alert.addButton(withTitle: "Cancel")
                            if alert.runModal() == .alertFirstButtonReturn {
                                save(library.templates.filter { $0.id != template.id })
                            }
                        }
                    }
                }
            }
        }.disabled(library.running || !config.enableWindowManagement)
    }

    private func ask(_ title: String, prompt: String, suggestion: String) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = prompt
        let field = NSTextField(string: suggestion)
        field.frame = NSRect(x: 0, y: 0, width: 290, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func newProject() {
        NSApp.activate(ignoringOtherApps: true)
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.message = "Choose a project folder to open in your editor and Terminal alongside a browser window."
        picker.prompt = "Choose Folder"
        guard picker.runModal() == .OK, let folder = picker.url else { return }
        let editorPicker = NSOpenPanel()
        editorPicker.directoryURL = URL(filePath: "/Applications")
        editorPicker.allowedContentTypes = [.applicationBundle]
        editorPicker.message = "Choose an editor that opens project folders in a new window."
        editorPicker.prompt = "Choose Editor"
        guard editorPicker.runModal() == .OK, let url = editorPicker.url, let editor = Bundle(url: url)?.bundleIdentifier else { return }
        guard let browser = resolveLinkBrowser() else { return report("No browser is available.") }
        let suggested = folder.lastPathComponent.components(separatedBy: .whitespacesAndNewlines).joined(separator: "-")
        guard let name = ask("New Coding Project", prompt: "Choose an empty workspace for the editor, Terminal, and browser.", suggestion: suggested) else { return }
        start(.coding(editor: editor, browser: browser.bundleId), name: name, folder: folder)
    }

    private func start(_ template: WorkspaceTemplate, name: String, folder: URL? = nil) {
        Task {
            do { try await library.open(template, name: name, folder: folder) }
            catch is CancellationError { return }
            catch { report(error.localizedDescription) }
        }
    }

    private func saveCurrent() {
        let workspace = focus.workspace
        guard let name = ask("Save Current Workspace", prompt: "Save apps and their layout without document names or contents.", suggestion: workspace.name) else { return }
        guard !name.isEmpty, !library.templates.contains(where: { $0.name == name }) else { return report("Give the template a unique name.") }
        guard let template = WorkspaceTemplate.capture(workspace, name: name) else { return report("This workspace has no windows to save.") }
        save(library.templates + [template])
    }

    private func save(_ templates: [WorkspaceTemplate]) {
        do { try library.save(templates) }
        catch { report(error.localizedDescription) }
    }

    private func report(_ description: String) {
        MessageModel.shared.message = Message(type: .notice, description: "Workspace Templates", body: description)
    }
}
