import Common
import Foundation
import SwiftUI

@MainActor
struct MenuBarLabel: View {
    @Environment(\.colorScheme) var menuColorScheme: ColorScheme
    @EnvironmentObject var viewModel: TrayMenuModel
    let color: Color?
    let style: MenuBarStyle?

    let hStackSpacing = CGFloat(6)
    let itemSize = CGFloat(40)
    let itemBorderSize = CGFloat(3)
    let itemCornerRadius = CGFloat(6)
    let attentionDotSize = CGFloat(13)
    let attentionDotGap = CGFloat(3)
    let attentionDotOverhang = CGFloat(5)

    private var finalColor: Color {
        return color ?? (menuColorScheme == .dark ? Color.white : Color.black)
    }

    init(style: MenuBarStyle? = nil, color: Color? = nil) {
        self.style = style
        self.color = color
    }

    var body: some View {
        let renderer = ImageRenderer(content: menuBarContent)
        if let cgImage = renderer.cgImage {
            // Using scale: 1 results in a blurry image for unknown reasons
            Image(cgImage, scale: 2, label: Text(textLabel))
        } else {
            // In case image can't be rendered fallback to plain text
            Text(textLabel)
        }
    }

    private var textLabel: String {
        (viewModel.eventLogWarning != nil ? "⚠ " : "") + viewModel.trayText
    }

    var menuBarContent: some View {
        return HStack(spacing: hStackSpacing) {
            if viewModel.eventLogWarning != nil {
                eventLogWarningSymbol(color: finalColor)
            }
            let style = style ?? viewModel.experimentalUISettings.displayStyle
            switch style {
                case .monospacedText: getText(for: .monospaced)
                case .systemText: getText(for: .default)
                case .squares:
                    squares
                    // Only the visible workspaces are drawn. One that wants the user joins them
                    let workspaces = viewModel.workspaces.filter { $0.wantsAttention && !$0.isVisible }
                    if !workspaces.isEmpty {
                        otherWorkspaces(with: workspaces)
                    }
                case .i3:
                    squares
                    let workspaces = viewModel.workspaces.filter { !$0.isEffectivelyEmpty && !$0.isVisible }
                    if !workspaces.isEmpty {
                        otherWorkspaces(with: workspaces)
                    }
                case .i3Ordered:
                    let modeItem = viewModel.trayItems.first { $0.type == .mode }
                    if let modeItem {
                        itemView(for: modeItem)
                        modeSeparator(with: .monospaced)
                    }
                    let orderedWorkspaces = viewModel.workspaces.filter { !$0.isEffectivelyEmpty || $0.isVisible }
                    ForEach(orderedWorkspaces, id: \.name) { item in
                        let trayItem = TrayItem(
                            type: .workspace,
                            name: item.name,
                            isActive: item.isFocused,
                            hasFullscreenWindows: item.hasFullscreenWindows,
                            wantsAttention: item.wantsAttention,
                        )
                        itemView(for: trayItem)
                            .opacity(item.isVisible || item.wantsAttention ? 1 : 0.5)
                    }
            }
        }
    }

    @ViewBuilder private func getText(for design: Font.Design) -> some View {
        if config.workspaceColors.isEmpty && config.workspaceIcons.isEmpty {
            Text(viewModel.trayText)
                .font(.system(.largeTitle, design: design))
                .foregroundStyle(finalColor)
        } else {
            HStack(spacing: 6) {
                ForEach(viewModel.trayItems, id: \.id) { item in
                    if item.type == .mode { Text(item.name) } else {
                        workspaceLabel(item.name).underline(item.isActive).bold(item.wantsAttention)
                        if item.hasFullscreenWindows { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    }
                }
                ForEach(viewModel.workspaces.filter { $0.wantsAttention && !$0.isVisible }, id: \.name) { item in
                    Text(attentionMarker)
                    workspaceLabel(item.name)
                }
            }.font(.system(.largeTitle, design: design)).foregroundStyle(finalColor)
        }
    }

    private var squares: some View {
        ForEach(viewModel.trayItems, id: \.id) { item in
            itemView(for: item)
            if item.type == .mode {
                modeSeparator(with: .monospaced)
            }
        }
    }

    private func otherWorkspaces(with otherWorkspaces: [WorkspaceViewModel]) -> some View {
        Group {
            Text("|")
                .font(.system(.largeTitle))
                .foregroundStyle(finalColor)
                .bold()
                .padding(.bottom, 6)
                .opacity(0.6)
            ForEach(otherWorkspaces, id: \.name) { item in
                itemView(for: TrayItem(
                    type: .workspace,
                    name: item.name,
                    isActive: false,
                    hasFullscreenWindows: item.hasFullscreenWindows,
                    wantsAttention: item.wantsAttention,
                ))
                // Dimmed because it isn't on screen. Not when it is asking to be
                .opacity(item.wantsAttention ? 1 : 0.6)
            }
        }
    }

    private func modeSeparator(with design: Font.Design) -> some View {
        Text(":")
            .font(.system(.largeTitle, design: design))
            .foregroundStyle(finalColor)
            .bold()
    }

    @ViewBuilder
    fileprivate func itemView(for item: TrayItem) -> some View {
        if item.wantsAttention {
            // A dot on the corner, with a ring cut out of the item around it so it reads on filled and
            // outlined squares alike. It hangs over the side to stay clear of the name
            framedItemView(for: item)
                .padding(.trailing, attentionDotOverhang)
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .frame(width: attentionDotSize + 2 * attentionDotGap, height: attentionDotSize + 2 * attentionDotGap)
                        .offset(x: attentionDotGap, y: -attentionDotGap)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .fill(finalColor)
                        .frame(width: attentionDotSize, height: attentionDotSize)
                }
        } else {
            framedItemView(for: item)
        }
    }

    @ViewBuilder
    private func framedItemView(for item: TrayItem) -> some View {
        let view = itemSubView(for: item)
        if item.hasFullscreenWindows {
            let strokeStyle = StrokeStyle(lineWidth: 2, lineCap: .square, lineJoin: .miter, miterLimit: 10, dash: [10, 5], dashPhase: 3)
            view
                .padding(4)
                .overlay {
                    RoundedRectangle(cornerRadius: itemCornerRadius, style: .continuous)
                        .strokeBorder(finalColor, style: strokeStyle)
                }
        } else {
            view
        }
    }

    @ViewBuilder
    fileprivate func itemSubView(for item: TrayItem) -> some View {
        // If workspace name contains emojis we use the plain emoji in text to avoid visibility issues scaling the emoji to fit the squares
        if item.type == .workspace, config.workspaceIcons[item.name] != nil || config.workspaceColors[item.name] != nil {
            workspaceLabel(item.name).font(.system(.largeTitle).bold()).frame(height: itemSize)
                .foregroundStyle(finalColor)
                .underline(item.isActive)
        } else if item.name.containsEmoji() {
            Text(item.name)
                .font(.system(.largeTitle))
                .foregroundStyle(finalColor)
                .frame(height: itemSize)
        } else {
            if let imageName = item.systemImageName {
                Image(systemName: imageName)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(finalColor)
                    .frame(width: itemSize, height: itemSize)
            } else {
                let text = Text(item.name)
                    .font(.system(.largeTitle))
                    .bold()
                    .padding(.horizontal, itemBorderSize * 2)
                    .frame(height: itemSize)
                if item.isActive {
                    ZStack {
                        text.background {
                            RoundedRectangle(cornerRadius: itemCornerRadius, style: .circular)
                        }
                        text.blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    .foregroundStyle(finalColor)
                    .frame(height: itemSize)
                } else {
                    text.background {
                        RoundedRectangle(cornerRadius: itemCornerRadius, style: .continuous)
                            .strokeBorder(lineWidth: itemBorderSize)
                    }
                    .foregroundStyle(finalColor)
                    .frame(height: itemSize)
                }
            }
        }
    }
}

extension String {
    fileprivate func containsEmoji() -> Bool {
        unicodeScalars.contains { $0.properties.isEmoji && $0.properties.isEmojiPresentation }
    }
}

/// Drawn on the menu bar while the event log isn't being written. See `refreshEventLogWarning`
func eventLogWarningSymbol(color: Color) -> some View {
    Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(.largeTitle))
        .foregroundStyle(color)
}

/// The paused label: a pause icon, with the event log warning next to it when there is one. The release
/// app sits paused through a whole debug session, so the warning can't live only on the normal label.
struct PausedMenuBarLabel: View {
    @Environment(\.colorScheme) var menuColorScheme: ColorScheme
    @EnvironmentObject var viewModel: TrayMenuModel

    var body: some View {
        if viewModel.eventLogWarning != nil,
           let cgImage = ImageRenderer(content: content).cgImage
        {
            Image(cgImage, scale: 2, label: Text("Paused. Event log not writing"))
        } else {
            Image(systemName: "pause.circle.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
        }
    }

    private var content: some View {
        let color = menuColorScheme == .dark ? Color.white : Color.black
        return HStack(spacing: 6) {
            eventLogWarningSymbol(color: color)
            Image(systemName: "pause.circle.fill")
                .font(.system(.largeTitle))
                .foregroundStyle(color)
        }
    }
}
