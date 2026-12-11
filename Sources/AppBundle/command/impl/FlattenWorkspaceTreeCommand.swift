import AppKit
import Common

struct FlattenWorkspaceTreeCommand: Command {
    let args: FlattenWorkspaceTreeCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache: Bool = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> Bool {
        guard let target = args.resolveTargetOrReportError(env, io) else { return false }
        windowHistory.changeLayout(in: target.workspace) { root in
            for window in root.allLeafWindowsRecursive {
                window.bind(to: root, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            }
        }
        return true
    }
}
