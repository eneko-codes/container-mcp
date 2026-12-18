import Foundation

extension Configuration {
    public var effectiveLogLimits: LogLimits { logs.effective }

    public var effectiveExecLimits: ExecLimits {
        ExecLimits(
            maximumTimeoutSeconds: min(exec.maximumTimeoutSeconds, ToolCatalog.longestOperationSeconds),
            maximumOutputBytes: min(exec.maximumOutputBytes, ToolStandard.longestResult))
    }

    public var effectivePullTimeoutSeconds: Int { min(pullTimeoutSeconds, ToolCatalog.longestOperationSeconds) }

    public var effectiveBuildTimeoutSeconds: Int { min(buildTimeoutSeconds, ToolCatalog.longestOperationSeconds) }
}

extension Configuration.LogLimits {
    public var effective: Configuration.LogLimits {
        Configuration.LogLimits(
            maximumLines: min(maximumLines, ToolStandard.longestResult),
            maximumBytes: min(maximumBytes, ToolStandard.longestResult))
    }
}
