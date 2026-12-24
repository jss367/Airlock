import AppKit
import SwiftUI

struct WorkspaceOverviewContent: View {
    @ObservedObject var state: WorkspaceOverviewState
    let display: WorkspaceOverviewDisplay
    let onActivate: @MainActor (WorkspaceOverviewTarget) -> Void
    @State private var isVisible: Bool = false

    private var width: CGFloat { display.frame.width }
    private var workspaces: [OverviewWorkspace] { state.workspaces.filter(display.includes) }

    private var tileWidth: CGFloat {
        WorkspaceOverviewLayout.tileWidth(availableWidth: width, columns: display.columns)
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                workspaceBar
                    .padding(.top, 40)
                if workspaces.isEmpty {
                    Text("No windows on this monitor")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    windowGrid
                }
                Text("←  → workspaces     ↓ or Tab windows     Return open     type a hint to jump     Esc close")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 16)
                    .accessibilityLabel("Left and Right select a workspace. Down or Tab moves into its windows. Return opens the selection. Typing the letters shown on a workspace or window opens it. Escape closes.")
            }
            // Fade only: scaling the scroll views while they appear leaves their content offset
            .opacity(isVisible ? 1.0 : 0.0)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.2)) {
                isVisible = true
            }
        }
    }

    // MARK: Workspace bar

    private var workspaceBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(workspaces) { workspace in
                        WorkspaceCard(
                            workspace: workspace,
                            thumbnails: state.thumbnails,
                            isSelected: workspace.id == state.selectedWorkspace?.id && state.selectedWindowIndex == nil,
                            hint: state.hints[.workspace(workspace.name)],
                            typedHint: state.typedHint,
                            action: { onActivate(.workspace(workspace.name)) },
                        )
                        .id(workspace.id)
                    }
                }
                .padding(.horizontal, WorkspaceOverviewLayout.horizontalPadding)
                .padding(.vertical, 4) // room for the selection ring
                .frame(minWidth: width) // center the bar when it's narrower than the screen
            }
            .task {
                if let workspace = state.selectedWorkspace, display.includes(workspace) { proxy.scrollTo(workspace.id, anchor: .center) }
            }
            .onChange(of: state.selectedWorkspaceIndex) {
                guard let workspace = state.selectedWorkspace, display.includes(workspace) else { return }
                withAnimation(.easeInOut(duration: 0.15)) { proxy.scrollTo(workspace.id, anchor: .center) }
            }
        }
    }

    // MARK: Window grid

    private var windowGrid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(workspaces) { workspace in
                        WorkspaceSection(
                            workspace: workspace,
                            thumbnails: state.thumbnails,
                            columns: display.columns,
                            tileWidth: tileWidth,
                            headerId: sectionId(workspace),
                            isSelected: workspace.id == state.selectedWorkspace?.id,
                            selectedWindowIndex: workspace.id == state.selectedWorkspace?.id ? state.selectedWindowIndex : nil,
                            hints: state.hints,
                            typedHint: state.typedHint,
                            onActivate: onActivate,
                        )
                    }
                }
                .padding(.horizontal, WorkspaceOverviewLayout.horizontalPadding)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The focused workspace may be far down the list. Its position is only known after the first layout
            .task { scrollToSelection(proxy) }
            .onChange(of: state.selectedWorkspaceIndex) {
                withAnimation(.easeInOut(duration: 0.15)) { scrollToSelection(proxy) }
            }
            .onChange(of: state.selectedWindowIndex) {
                withAnimation(.easeInOut(duration: 0.15)) { scrollToSelection(proxy) }
            }
        }
    }

    private func sectionId(_ workspace: OverviewWorkspace) -> String { "section-" + workspace.name }

    /// Bring the selected workspace's windows to the top, or the selected window into view
    private func scrollToSelection(_ proxy: ScrollViewProxy) {
        guard let workspace = state.selectedWorkspace, display.includes(workspace) else { return }
        if let window = state.selectedWindow {
            proxy.scrollTo(window.id)
        } else {
            proxy.scrollTo(sectionId(workspace), anchor: .top)
        }
    }
}

// MARK: - Selection

/// The one selection treatment, shared by cards and tiles: an accent ring. Hovering only lightens the background
private struct OverviewHighlight: View {
    let isSelected: Bool
    let isHovered: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        shape
            .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(isHovered ? 0.14 : 0.05))
            .overlay(shape.strokeBorder(Color.accentColor, lineWidth: isSelected ? 3 : 0))
    }
}

// MARK: - Workspace card

private struct WorkspaceCard: View {
    let workspace: OverviewWorkspace
    let thumbnails: [UInt32: CGImage]
    let isSelected: Bool
    let hint: String?
    let typedHint: String
    let action: () -> Void
    @State private var isHovered = false

    private var displayName: WorkspaceDisplayName { config.workspaceDisplayName(workspace.name) }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                WorkspaceMiniature(workspace: workspace, thumbnails: thumbnails)
                    .frame(
                        width: WorkspaceOverviewLayout.cardThumbnailSize.width,
                        height: WorkspaceOverviewLayout.cardThumbnailSize.height,
                    )
                    .overlay(alignment: .topLeading) { HintBadge(hint: hint, typed: typedHint) }

                HStack(spacing: 6) {
                    displayName.label
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if workspace.isFocused {
                        // Quieter than the selection ring: where the user is, not where Return goes
                        Text("Current")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.12)))
                    }
                }
                .frame(maxWidth: WorkspaceOverviewLayout.cardThumbnailSize.width)
            }
            .padding(10)
            .background(OverviewHighlight(isSelected: isSelected, isHovered: isHovered))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(hint.map { "Type \($0.uppercased()) to open" } ?? "")
        .accessibilityAction(.default, action)
    }

    private var accessibilityLabel: String {
        let count = workspace.windows.count
        let windows = count == 0 ? "no windows" : count == 1 ? "1 window" : "\(count) windows"
        return "Workspace \(displayName.fullName), \(windows)" + (workspace.isFocused ? ", current workspace" : "")
    }
}

/// The workspace's windows laid out as they are on its monitor
private struct WorkspaceMiniature: View {
    let workspace: OverviewWorkspace
    let thumbnails: [UInt32: CGImage]

    var body: some View {
        // Back to front, so the windows in front are drawn last
        let placed = workspace.windows.filter { $0.unitFrame != nil }.sorted { $0.stackingOrder > $1.stackingOrder }
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.08))
            if workspace.windows.isEmpty {
                Text("Empty")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if placed.isEmpty {
                // macOS didn't report where the windows are
                HStack(spacing: 6) {
                    ForEach(workspace.windows.prefix(4)) { window in
                        AppIcon(icon: window.icon, size: 28)
                    }
                }
            } else {
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        ForEach(placed) { window in
                            let frame = window.unitFrame ?? .zero
                            MiniatureWindow(window: window, thumbnail: thumbnails[window.id])
                                .frame(
                                    width: max(1, frame.width * geometry.size.width),
                                    height: max(1, frame.height * geometry.size.height),
                                )
                                .offset(x: frame.minX * geometry.size.width, y: frame.minY * geometry.size.height)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                }
                .aspectRatio(workspace.monitorAspectRatio, contentMode: .fit)
                .clipped()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct MiniatureWindow: View {
    let window: OverviewWindow
    let thumbnail: CGImage?

    var body: some View {
        if let thumbnail {
            Image(decorative: thumbnail, scale: 2)
                .resizable()
        } else {
            // Not captured yet, or screen recording isn't allowed
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.primary.opacity(0.16))
                .overlay(AppIcon(icon: window.icon, size: 20))
                .padding(1)
        }
    }
}

// MARK: - Window grid

private struct WorkspaceSection: View {
    let workspace: OverviewWorkspace
    let thumbnails: [UInt32: CGImage]
    let columns: Int
    let tileWidth: CGFloat
    /// What the grid scrolls to when the workspace is selected
    let headerId: String
    let isSelected: Bool
    let selectedWindowIndex: Int?
    let hints: [WorkspaceOverviewTarget: String]
    let typedHint: String
    let onActivate: @MainActor (WorkspaceOverviewTarget) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let displayName = config.workspaceDisplayName(workspace.name)
            displayName.label
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel("Workspace \(displayName.fullName)")
                .id(headerId)

            if workspace.windows.isEmpty {
                Text("No windows")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
            }
            ForEach(Array(stride(from: 0, to: workspace.windows.count, by: columns)), id: \.self) { rowStart in
                HStack(alignment: .top, spacing: WorkspaceOverviewLayout.tileSpacing) {
                    ForEach(rowStart ..< min(rowStart + columns, workspace.windows.count), id: \.self) { index in
                        let window = workspace.windows[index]
                        WindowTile(
                            window: window,
                            workspaceName: displayName.fullName,
                            thumbnail: thumbnails[window.id],
                            width: tileWidth,
                            isSelected: index == selectedWindowIndex,
                            hint: hints[.window(window.id)],
                            typedHint: typedHint,
                            action: { onActivate(.window(window.id)) },
                        )
                        .id(window.id)
                    }
                }
            }
        }
    }
}

private struct WindowTile: View {
    let window: OverviewWindow
    let workspaceName: String
    let thumbnail: CGImage?
    let width: CGFloat
    let isSelected: Bool
    let hint: String?
    let typedHint: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let contentWidth = width - 2 * WorkspaceOverviewLayout.tilePadding
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 2)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                    } else {
                        // Not captured yet, or screen recording isn't allowed
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(.quaternary)
                        AppIcon(icon: window.icon, size: 56)
                    }
                }
                .frame(width: contentWidth, height: (contentWidth * 0.625).rounded())
                .overlay(alignment: .topLeading) { HintBadge(hint: hint, typed: typedHint) }

                HStack(spacing: 6) {
                    AppIcon(icon: window.icon, size: 16)
                    Text(window.displayTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: contentWidth)
            }
            .padding(WorkspaceOverviewLayout.tilePadding)
            .background(OverviewHighlight(isSelected: isSelected, isHovered: isHovered))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovered = $0 }
        .help(window.title.isEmpty ? window.appName : "\(window.appName) — \(window.title)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.title.isEmpty ? window.appName : "\(window.appName), \(window.title)")
        .accessibilityValue("Workspace \(workspaceName)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(hint.map { "Type \($0.uppercased()) to open" } ?? "")
        .accessibilityAction(.default, action)
    }
}

/// The letters that open a workspace or window. Once some are typed, only the hints that still match
/// stay, with the typed letters faded
private struct HintBadge: View {
    let hint: String?
    let typed: String

    var body: some View {
        if let hint, hint.hasPrefix(typed) {
            HStack(spacing: 0) {
                Text(typed.uppercased()).foregroundStyle(.black.opacity(0.35))
                Text(hint.dropFirst(typed.count).uppercased()).foregroundStyle(.black)
            }
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(red: 1, green: 0.85, blue: 0.35))
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1),
            )
            .padding(6)
            .accessibilityHidden(true)
        }
    }
}

private struct AppIcon: View {
    let icon: NSImage?
    let size: CGFloat

    var body: some View {
        Image(nsImage: icon ?? NSImage(named: NSImage.applicationIconName) ?? NSImage())
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
