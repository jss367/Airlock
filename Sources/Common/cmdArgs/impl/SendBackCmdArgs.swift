public struct SendBackCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .sendBack,
        allowInConfig: true,
        help: send_back_help_generated,
        flags: [:],
        posArgs: [],
    )
}
