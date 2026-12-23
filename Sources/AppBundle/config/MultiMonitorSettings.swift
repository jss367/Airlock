import AppKit
import Common
import TOMLKit

enum WorkspaceOverviewMode: String, Sendable {
    case active
    case mirror
    case perMonitor = "per-monitor"
}

/// Settings used while more than one monitor is connected. Optional overrides inherit the top-level value.
struct MultiMonitorSettings: ConvenienceCopyable, Equatable, Sendable {
    var preventFocusStealing: PreventFocusStealingMode? = nil
    var appSwitchingScope: AppSwitchingScope? = nil
    var workspaceOverview: WorkspaceOverviewMode = .active

    static let `default` = MultiMonitorSettings()
}

let multiMonitorTableKey = "multi-monitor"

private let multiMonitorParser: [String: any ParserProtocol<MultiMonitorSettings>] = [
    "workspace-overview": Parser(\.workspaceOverview) { raw, backtrace in
        parseString(raw, backtrace).flatMap {
            WorkspaceOverviewMode(rawValue: $0)
                .orFailure(.semantic(backtrace, "Can't parse workspace-overview '\($0)'. Expected: active|mirror|per-monitor"))
        }
    },
    "prevent-focus-stealing": Parser(\.preventFocusStealing) { parsePreventFocusStealing($0, $1).map(Optional.some) },
    "app-switching-scope": Parser(\.appSwitchingScope) { parseAppSwitchingScope($0, $1).map(Optional.some) },
]

func parseMultiMonitor(_ raw: TOMLValueConvertible, _ backtrace: TomlBacktrace, _ errors: inout [TomlParseError]) -> MultiMonitorSettings {
    parseTable(raw, .default, multiMonitorParser, backtrace, &errors)
}

extension Config {
    /// `prevent-focus-stealing` with the `[multi-monitor]` value applied when it applies
    func preventFocusStealing(monitorCount: Int) -> PreventFocusStealingMode {
        monitorCount > 1 ? multiMonitor.preventFocusStealing ?? preventFocusStealing : preventFocusStealing
    }

    /// `app-switching-scope` with the `[multi-monitor]` value applied when it applies
    func appSwitchingScope(monitorCount: Int) -> AppSwitchingScope {
        monitorCount > 1 ? multiMonitor.appSwitchingScope ?? appSwitchingScope : appSwitchingScope
    }

    /// The `prevent-focus-stealing` mode in effect with the monitors connected right now
    @MainActor var activePreventFocusStealing: PreventFocusStealingMode {
        preventFocusStealing(monitorCount: connectedMonitorCount)
    }

    /// The `app-switching-scope` in effect with the monitors connected right now
    @MainActor var activeAppSwitchingScope: AppSwitchingScope {
        appSwitchingScope(monitorCount: connectedMonitorCount)
    }
}

/// Mirrored displays count once, as they do in `NSScreen.screens`. Unit tests always have one monitor
@MainActor var connectedMonitorCount: Int {
    isUnitTest ? monitors.count : NSScreen.screens.count
}
