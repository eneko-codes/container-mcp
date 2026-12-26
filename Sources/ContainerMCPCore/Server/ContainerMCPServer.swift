import Foundation
import Synchronization

public enum ContainerMCPServer {
    public static let version = "2.1.0"

    public static func handler(tools: ContainerTools, log: @escaping @Sendable (String) -> Void) -> MCPHandler {
        MCPHandler(
            name: ServerPaths.serverName, version: version,
            catalog: ToolCatalog.tools, tools: tools, log: log)
    }
}

public struct ContainerTools: ToolHandler {
    private let dispatcher: ToolDispatcher
    private let write: @Sendable (String) -> Void

    public init(dispatcher: ToolDispatcher, write: @escaping @Sendable (String) -> Void) {
        self.dispatcher = dispatcher
        self.write = write
    }

    public func handle(_ call: ToolCall) async -> ToolOutput {
        guard let token = call.progressToken else {
            return await dispatcher.call(name: call.name, arguments: call.arguments)
        }
        let progress = CallProgress(token: token, write: write)
        let output = await dispatcher.call(name: call.name, arguments: call.arguments, progress: progress.sink)
        progress.finish()
        return output
    }
}

final class CallProgress: Sendable {
    private struct State {
        var finished = false
        var lastSent: Double?
        var lastReceived: Double?
        var base: Double = 0
    }

    private let token: Value
    private let write: @Sendable (String) -> Void
    private let state = Mutex(State())

    init(token: Value, write: @escaping @Sendable (String) -> Void) {
        self.token = token
        self.write = write
    }

    var sink: ProgressSink {
        ProgressSink { [self] completed, total, message in
            send(completed: completed, total: total, message: message)
        }
    }

    func send(completed: Double, total: Double?, message: String?) {
        state.withLock { state in
            guard !state.finished else { return }
            if let lastReceived = state.lastReceived, completed < lastReceived {
                state.base = state.lastSent ?? 0
            }
            state.lastReceived = completed
            let progress = state.base + completed
            if let lastSent = state.lastSent, progress <= lastSent { return }
            guard
                let line = MCPHandler.progress(
                    token: token, progress: progress, total: total.map { state.base + $0 }, message: message)
            else { return }
            state.lastSent = progress
            write(line)
        }
    }

    func finish() {
        state.withLock { $0.finished = true }
    }
}

public final class ProtocolWriter: Sendable {
    private let output: Mutex<FileHandle>

    public init(fileDescriptor: Int32) {
        output = Mutex(FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: false))
    }

    public func write(_ line: String) {
        let data = Data((line + "\n").utf8)
        output.withLock { output in try? output.write(contentsOf: data) }
    }
}
