import Common

struct UndoWindowActionCommand: Command {
    let args: UndoWindowActionCmdArgs
    let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> Bool {
        windowHistory.undo(io)
    }
}
