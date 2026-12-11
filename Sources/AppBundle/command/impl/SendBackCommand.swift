import Common

struct SendBackCommand: Command {
    let args: SendBackCmdArgs
    let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> Bool {
        windowHistory.sendBack(focus.windowOrNil, io)
    }
}
