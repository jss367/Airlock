public struct SummonChromeCmdArgs: CmdArgs {
    public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .summonChrome,
        allowInConfig: true,
        help: summon_chrome_help_generated,
        flags: ["--profile": singleValueSubArgParser(\.profile, "<profile>") { $0 }],
        posArgs: [],
    )

    public var profile: String?
}
