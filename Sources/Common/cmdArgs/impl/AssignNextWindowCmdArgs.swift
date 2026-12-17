public struct AssignNextWindowCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .assignNextWindow,
        help: assign_next_window_help_generated,
        flags: [
            "--app-id": singleValueSubArgParser(\.appId, "<bundle-id>") { .success($0) },
            "--pid": singleValueSubArgParser(\.pid, "<pid>") { Int32($0).toResult("Can't convert to Int32") },
            "--timeout": singleValueSubArgParser(\.timeoutSeconds, "<seconds>", parseTimeoutSeconds),
            "--fill": trueBoolFlag(\.fill),
            "--keep-focus": trueBoolFlag(\.keepFocus),
            "--cancel": trueBoolFlag(\.cancel),
        ],
        posArgs: [
            doubleDashArg(mandatory: false),
            newMandatoryPosArgParser(\.target, parseWorkspaceName, placeholder: "<workspace>"),
        ],
    )

    public var appId: String?
    public var pid: Int32?
    public var timeoutSeconds: Double?
    public var fill: Bool = false
    public var keepFocus: Bool = false
    public var cancel: Bool = false
    public var target: Lateinit<WorkspaceName> = .uninitialized
}

extension AssignNextWindowCmdArgs {
    public var appIdOrAny: String { appId ?? "*" }
    public var timeoutOrDefault: Double { timeoutSeconds ?? 5 }
}

func parseAssignNextWindowCmdArgs(_ args: StrArrSlice) -> ParsedCmd<AssignNextWindowCmdArgs> {
    parseSpecificCmdArgs(AssignNextWindowCmdArgs(rawArgs: args), args)
        .filterNot("--cancel is incompatible with --fill") { $0.cancel && $0.fill }
        .filterNot("--cancel is incompatible with --timeout") { $0.cancel && $0.timeoutSeconds != nil }
        .filterNot("--cancel is incompatible with --keep-focus") { $0.cancel && $0.keepFocus }
}

private func parseTimeoutSeconds(_ str: String) -> ResOrStr<Double> {
    guard let seconds = Double(str), seconds.isFinite, seconds > 0 else {
        return .failure("Can't convert '\(str)' to a positive number of seconds")
    }
    return .success(seconds)
}

private func parseWorkspaceName(i: PosArgParserInput) -> ParsedCliArgs<WorkspaceName> {
    .init(WorkspaceName.parse(i.arg), advanceBy: 1)
}
