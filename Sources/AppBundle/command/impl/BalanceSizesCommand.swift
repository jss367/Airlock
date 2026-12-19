import AppKit
import Common
import Foundation

struct BalanceSizesCommand: Command {
    let args: BalanceSizesCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) -> Bool {
        guard let target = args.resolveTargetOrReportError(env, io) else { return false }
        windowHistory.changeLayout(in: target.workspace, balance)
        return true
    }
}

@MainActor
private func balance(_ parent: TilingContainer) {
    // Layout converts equal weights into equal pixel sizes. Resetting them to
    // one again would replace the undo snapshot without changing the layout.
    if parent.layout == .tiles, let first = parent.children.first {
        let weight = first.getWeight(parent.orientation)
        if parent.children.dropFirst().contains(where: { $0.getWeight(parent.orientation) != weight }) {
            for child in parent.children { child.setWeight(parent.orientation, 1) }
        }
    }
    for case let child as TilingContainer in parent.children { balance(child) }
}
