# Sources

| Target | Role |
|---|---|
| `ContainerMCPCore` | Everything that decides: configuration loading, path resolution, the `Policy` rules, tool schemas and the `ToolDispatcher` that runs each call through the policy. It knows the container service only through the `ContainerBackend` protocol. The files at its top (`MCPServer`, `Value`, `ToolStandard`, `CallLog`, `UserHome`, `FinderAlias`) are the MCP layer, the call log and the following of Finder aliases shared unchanged with the owner's other servers; `Server/` connects it to the dispatcher and sends progress notifications. |
| `ContainerMCPNative` | `NativeBackend`, the only `ContainerBackend` used in production. It calls apple/container's client library and adapts the CLI's run, exec, build and system-start procedures without their terminal parts. |
| `container-mcp` | The executable: protects stdout for MCP, clears its environment, loads the configuration and serves the tools over stdio. Its `Resources/Info.plist` is linked into the binary. |
| `container-mcp-probe` | A development MCP client that starts the server and drives every tool, speaking JSON-RPC lines over the server's stdio. |
