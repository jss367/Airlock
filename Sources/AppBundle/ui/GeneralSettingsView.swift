import AppKit
import Common
import SwiftUI

/// The General tab of the Settings window: running state and the feature switches.
struct GeneralSettingsPane: View {
    @ObservedObject var model: TrayMenuModel
    @State private var monitorCount = connectedMonitorCount
    @State private var isDefaultBrowser = isAirlockDefaultBrowser

    var body: some View {
        SettingsPane {
            runningStatus
            if !model.isEnabled { pausedBanner }
            SettingsSection(title: "Behavior") {
                SettingsRow(
                    title: "Prevent focus stealing",
                    summary: "Stops apps from taking focus on their own. Across workspaces blocks jumps to another workspace. Always blocks every focus change you didn't start.",
                    disabledReason: unmetReason(preventFocusStealingRequirement, config),
                ) {
                    Picker("Prevent focus stealing", selection: preventFocusStealingBinding()) {
                        ForEach(PreventFocusStealingMode.allCases, id: \.self) { mode in
                            Text(mode.menuTitle).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                ForEach(behaviorFeatures) { feature in
                    Divider()
                    featureRow(feature)
                    if feature.key == "enable-workspace-app-switching" {
                        Divider()
                        appSwitchingScopeRow
                    }
                }
            }
            appPreferences
            multiMonitorSection
            SettingsSection(title: "App") {
                ForEach(Array(appFeatures.enumerated()), id: \.element.id) { index, feature in
                    if index > 0 { Divider() }
                    featureRow(feature)
                }
                Divider()
                defaultBrowserRow
            }
            Text("Changes are saved to your config file.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
        }
    }

    private var appPreferences: some View {
        SettingsSection(title: "App preferences") {
            SettingsRow(title: "When opening an app", summary: "Choose how the launcher and summon shortcuts handle windows on other workspaces.") {
                Button("Choose App…") {
                    let panel = NSOpenPanel()
                    panel.directoryURL = URL(filePath: "/Applications")
                    panel.allowedContentTypes = [.applicationBundle]
                    if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier, config.appBehavior[id] == nil {
                        setSettingsValue(table: "app-behavior", key: id, value: "'bring'")
                    }
                }
            }
            ForEach(Set(config.appBehavior.keys).union(config.appWorkspaces.keys).sorted(), id: \.self) { id in
                Divider()
                let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent ?? id
                SettingsRow(title: name, summary: config.appWorkspaces[id].map { "Assigned to workspace \($0)" } ?? id) {
                    HStack {
                        Picker(name, selection: Binding(
                            get: { config.appBehavior[id] ?? .bring },
                            set: { setSettingsValue(table: "app-behavior", key: id, value: "'\($0.rawValue)'") },
                        )) {
                            Text("Bring here").tag(AppBehavior.bring)
                            Text("Visit window").tag(AppBehavior.visit)
                            Text("New window if absent").tag(AppBehavior.newWindow)
                            Text("Follow project").tag(AppBehavior.project)
                        }.labelsHidden().fixedSize()
                        Menu {
                            Button("No assigned workspace") { removeSettingsValue(table: "app-workspaces", key: id) }
                            Divider()
                            ForEach(model.workspaces, id: \.name) { workspace in
                                Button(workspace.name) {
                                    setSettingsValue(table: "app-workspaces", key: id, value: tomlStringValue(workspace.name))
                                }
                            }
                        } label: {
                            Image(systemName: config.appWorkspaces[id] == nil ? "pin" : "pin.fill")
                        }.fixedSize().accessibilityLabel("Assign \(name) to a workspace")
                        Button {
                            if config.appBehavior[id] != nil { removeSettingsValue(table: "app-behavior", key: id) }
                            if config.appWorkspaces[id] != nil { removeSettingsValue(table: "app-workspaces", key: id) }
                        } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.borderless).accessibilityLabel("Remove \(name) preference")
                    }
                }
            }
        }
    }

    private var defaultBrowserRow: some View {
        SettingsRow(
            title: "Open links on the focused workspace",
            summary: "As the default web browser, \(airlockAppName) receives each link you click and passes it to your browser. The link opens in the browser's window on your workspace, or in a new window if it has none there. Name the browser in the [links] table of the config.",
        ) {
            if isDefaultBrowser {
                Text("\(airlockAppName) is the default browser")
                    .foregroundStyle(.secondary)
            } else {
                Button("Make Default Browser") {
                    makeAirlockDefaultBrowser { isDefaultBrowser = isAirlockDefaultBrowser }
                }
            }
        }
        .onAppear { isDefaultBrowser = isAirlockDefaultBrowser }
    }

    private var appSwitchingScopeRow: some View {
        SettingsRow(
            title: "App switching scope",
            summary: "Which windows ⌘Tab and ⌘` cycle through. Current workspace and Visible workspaces (the ones shown on a monitor) also cover the workspaces listed in shared-workspaces. With All workspaces, picking a window on another workspace switches to that workspace.",
            disabledReason: unmetReason(.workspaceAppSwitching, config),
        ) {
            Picker("App switching scope", selection: appSwitchingScopeBinding()) {
                ForEach(AppSwitchingScope.allCases, id: \.self) { scope in
                    Text(scope.menuTitle).tag(scope)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    /// The `[multi-monitor]` table. The first two pickers can inherit the value above
    private var multiMonitorSection: some View {
        SettingsSection(title: "With more than one monitor") {
            Text(multiMonitorStatus)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            SettingsRow(
                title: "Prevent focus stealing",
                summary: "Replaces Prevent focus stealing above.",
                disabledReason: unmetReason(preventFocusStealingRequirement, config),
            ) {
                Picker("Prevent focus stealing with more than one monitor", selection: multiMonitorBinding(key: "prevent-focus-stealing", \.preventFocusStealing)) {
                    Text("Same as above").tag(PreventFocusStealingMode?.none)
                    ForEach(PreventFocusStealingMode.allCases, id: \.self) { mode in
                        Text(mode.menuTitle).tag(PreventFocusStealingMode?.some(mode))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            Divider()
            SettingsRow(
                title: "App switching scope",
                summary: "Replaces App switching scope above.",
                disabledReason: unmetReason(.workspaceAppSwitching, config),
            ) {
                Picker("App switching scope with more than one monitor", selection: multiMonitorBinding(key: "app-switching-scope", \.appSwitchingScope)) {
                    Text("Same as above").tag(AppSwitchingScope?.none)
                    ForEach(AppSwitchingScope.allCases, id: \.self) { scope in
                        Text(scope.menuTitle).tag(AppSwitchingScope?.some(scope))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            Divider()
            SettingsRow(
                title: "Workspace overview",
                summary: "Show all workspaces on the active monitor, mirror them on every monitor, or show each monitor’s own workspaces.",
            ) {
                Picker("Workspace overview with more than one monitor", selection: Binding(
                    get: { config.multiMonitor.workspaceOverview },
                    set: { setSettingsValue(table: multiMonitorTableKey, key: "workspace-overview", value: "'\($0.rawValue)'") },
                )) {
                    Text("Active monitor only").tag(WorkspaceOverviewMode.active)
                    Text("Mirror on all monitors").tag(WorkspaceOverviewMode.mirror)
                    Text("Per monitor").tag(WorkspaceOverviewMode.perMonitor)
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            monitorCount = connectedMonitorCount
        }
    }

    private var multiMonitorStatus: String {
        monitorCount > 1
            ? "\(monitorCount) monitors are connected. These settings apply now."
            : "These settings will apply when you connect another monitor."
    }

    private var runningStatus: some View {
        HStack(spacing: 10) {
            Label(
                model.isEnabled ? "\(airlockAppName) is running" : "\(airlockAppName) is paused",
                systemImage: model.isEnabled ? "circle.fill" : "pause.circle.fill",
            )
            .font(.title3.weight(.medium))
            .foregroundStyle(model.isEnabled ? Color.green : Color.secondary)
            Spacer()
            Button(model.isEnabled ? "Pause \(airlockAppName)" : "Resume \(airlockAppName)") {
                setAirlockEnabled(!model.isEnabled)
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 4)
    }

    private var pausedBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "pause.circle.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Airlock is paused. Every window is visible and none of these features run. Changes you make here are saved and take effect when you resume.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func featureRow(_ feature: BoolFeature) -> some View {
        SettingsRow(title: feature.title, summary: feature.summary, disabledReason: unmetReason(feature.requirement, config)) {
            Toggle(feature.title, isOn: binding(for: feature))
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }
}

@MainActor
private func setAirlockEnabled(_ isOn: Bool) {
    Task {
        await withErrorReporting("Pausing or resuming Airlock", userMessage: "Airlock could not change its running state.") {
            try await runEnableCommandFromUi(isOn ? .on : .off)
        }
    }
}
