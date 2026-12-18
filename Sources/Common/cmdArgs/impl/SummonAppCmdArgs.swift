public struct SummonAppCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .summonApp,
        allowInConfig: true,
        help: summon_app_help_generated,
        flags: [
            "--bring-here": trueBoolFlag(\.bringHere),
            "--new-window": trueBoolFlag(\.newWindow),
            "--new-window-if-absent": trueBoolFlag(\.newWindowIfAbsent),
        ],
        posArgs: [newMandatoryPosArgParser(\.appName, consumeStrCliArg, placeholder: "<app-name>")],
        conflictingOptions: [
            ["--bring-here", "--new-window", "--new-window-if-absent"],
        ],
    )

    public var appName: Lateinit<String> = .uninitialized
    public var bringHere: Bool = false
    public var newWindow: Bool = false
    public var newWindowIfAbsent: Bool = false
}
