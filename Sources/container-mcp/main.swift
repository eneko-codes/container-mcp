import ContainerMCPCore
import ContainerMCPNative
import Darwin
import Foundation

let protocolOutput = dup(STDOUT_FILENO)
guard protocolOutput >= 0, dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else {
    FileHandle.standardError.write(Data("container-mcp: cannot set up the protocol stream\n".utf8))
    exit(1)
}
_ = fcntl(protocolOutput, F_SETFD, FD_CLOEXEC)

HostEnvironment.scrub()

let paths = ServerPaths.forCurrentUser()
let configurationState = ConfigurationLoader.load(arguments: Array(CommandLine.arguments.dropFirst()))
switch configurationState {
case .loaded:
    FileHandle.standardError.write(Data("container-mcp: policy loaded from the extension settings\n".utf8))
case .missing:
    FileHandle.standardError.write(Data("container-mcp: started without policy settings; only read tools work\n".utf8))
case .writeToolsDisabled:
    FileHandle.standardError.write(Data("container-mcp: write tools are off in the extension settings; only read tools work\n".utf8))
case .invalid:
    FileHandle.standardError.write(Data("container-mcp: invalid extension settings; only read tools work, container_status says why\n".utf8))
}

let dispatcher = ToolDispatcher(
    backend: NativeBackend(), configurationState: configurationState, paths: paths,
    ownedImages: OwnedImages(path: paths.stateFile))

let writer = ProtocolWriter(fileDescriptor: protocolOutput)
await serve(
    lines: FileHandle.standardInput.bytes.lines,
    handler: ContainerMCPServer.handler(
        tools: ContainerTools(dispatcher: dispatcher, write: writer.write),
        log: CallLog(server: ServerPaths.serverName).append),
    write: writer.write)
