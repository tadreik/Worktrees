import Foundation

/// Output of a finished command.
nonisolated struct ShellResult: Sendable {
    /// Exit status.
    var status: Int32
    /// Everything written to stdout.
    var stdout: String
    /// Everything written to stderr.
    var stderr: String
}

/// A command that exited unsuccessfully.
nonisolated struct ShellError: LocalizedError, Sendable {
    /// The command line, for display.
    var command: String
    /// Exit status.
    var status: Int32
    /// What the command wrote to stderr (or stdout if stderr was empty).
    var output: String

    var errorDescription: String? {
        let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? "\(command) failed (exit \(status))." : detail
    }
}

/// Runs command-line tools. Arguments are always passed as an argv array, never through a shell.
nonisolated enum Shell {
    /// PATH for child processes; GUI apps start with a minimal one that lacks Homebrew.
    private static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// Runs `tool` (looked up on PATH) and returns its output, throwing on a non-zero exit.
    ///
    /// - Parameters:
    ///   - tool: Executable name, such as `git`.
    ///   - arguments: Arguments, passed verbatim.
    ///   - directory: Working directory.
    ///   - onLine: Called with each output line as it arrives (stdout and stderr).
    /// Cancelling the calling task terminates the process.
    @discardableResult
    @concurrent
    static func run(
        _ tool: String,
        _ arguments: [String],
        in directory: URL? = nil,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ShellResult {
        let result = try await runAllowingFailure(tool, arguments, in: directory, onLine: onLine)
        guard result.status == 0 else {
            throw ShellError(
                command: ([tool] + arguments).joined(separator: " "),
                status: result.status,
                output: result.stderr.isEmpty ? result.stdout : result.stderr
            )
        }
        return result
    }

    /// Like `run`, but returns non-zero exits instead of throwing.
    @concurrent
    static func runAllowingFailure(
        _ tool: String,
        _ arguments: [String],
        in directory: URL? = nil,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ShellResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [tool] + arguments
        if let directory { process.currentDirectoryURL = directory }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = searchPath
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        process.environment = environment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let (exits, exitContinuation) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { finished in
            exitContinuation.yield(finished.terminationStatus)
            exitContinuation.finish()
        }

        let stdoutChunks = chunks(of: stdoutPipe.fileHandleForReading)
        let stderrChunks = chunks(of: stderrPipe.fileHandleForReading)
        try process.run()
        let pid = process.processIdentifier

        // Unstructured tasks, not `async let`: `async let` inside `withTaskCancellationHandler` crashes the
        // concurrency runtime (`__cxa_pure_virtual` in `AsyncTask::completeFuture`). Killing the process on
        // cancellation closes both pipes, so these still finish.
        let out = Task { await collect(stdoutChunks, onLine: onLine) }
        let err = Task { await collect(stderrChunks, onLine: onLine) }
        return try await withTaskCancellationHandler {
            let stdout = await out.value
            let stderr = await err.value
            var status: Int32 = -1
            for await code in exits { status = code }
            try Task.checkCancellation()
            return ShellResult(status: status, stdout: stdout, stderr: stderr)
        } onCancel: {
            kill(pid, SIGTERM)
        }
    }

    /// Streams a pipe's data as it becomes readable, finishing at end of file.
    ///
    /// Uses `readabilityHandler` (dispatch sources) rather than `FileHandle.bytes`: the latter does blocking
    /// reads on one process-wide serial queue, so a quiet stderr pipe can stall every other reader and deadlock
    /// a child process that is blocked writing to a full stdout pipe.
    private static func chunks(of handle: FileHandle) -> AsyncStream<Data> {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        handle.readabilityHandler = { readable in
            let data = readable.availableData
            if data.isEmpty {
                readable.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        return stream
    }

    /// Reads a pipe to the end, reporting complete lines as they arrive.
    @concurrent
    private static func collect(_ chunks: AsyncStream<Data>, onLine: (@Sendable (String) -> Void)?) async -> String {
        var all = Data()
        var line = Data()
        for await chunk in chunks {
            all.append(chunk)
            guard let onLine else { continue }
            for byte in chunk {
                if byte == 0x0A {
                    onLine(String(decoding: line, as: UTF8.self))
                    line.removeAll(keepingCapacity: true)
                } else {
                    line.append(byte)
                }
            }
        }
        if let onLine, !line.isEmpty { onLine(String(decoding: line, as: UTF8.self)) }
        return String(decoding: all, as: UTF8.self)
    }
}
