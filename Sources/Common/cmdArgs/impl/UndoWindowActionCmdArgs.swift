public struct UndoWindowActionCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .undoWindowAction,
        allowInConfig: true,
        help: undo_window_action_help_generated,
        flags: [:],
        posArgs: [],
    )
}
