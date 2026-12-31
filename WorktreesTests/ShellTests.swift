import Foundation
import Synchronization
import Testing
@testable import Worktrees

/// Running child processes.
@Suite(.timeLimit(.minutes(1)))
struct ShellTests {
    /// Regression: large stdout plus late stderr used to deadlock when pipes were read with `FileHandle.bytes`.
    @Test func largeOutputOnBothPipesDoesNotDeadlock() async throws {
        let script = "head -c 300000 /dev/zero | tr '\\0' a; echo done >&2"
        async let first = Shell.run("sh", ["-c", script])
        async let second = Shell.run("sh", ["-c", script])
        let results = try await [first, second]
        for result in results {
            #expect(result.stdout.count == 300_000)
            #expect(result.stderr == "done\n")
        }
    }

    @Test func nonZeroExitThrowsWithStderr() async {
        await #expect(throws: ShellError.self) {
            try await Shell.run("sh", ["-c", "echo nope >&2; exit 3"])
        }
    }

    @Test func streamsLinesAsTheyArrive() async throws {
        let collector = LineCollector()
        try await Shell.run("sh", ["-c", "printf 'a\\nb\\nc'"], onLine: { collector.add($0) })
        #expect(collector.lines == ["a", "b", "c"])
    }
}

/// Collects lines from a `@Sendable` callback for assertions.
nonisolated private final class LineCollector: Sendable {
    /// Lines received so far.
    private let storage = Mutex<[String]>([])
    /// Appends a line.
    func add(_ line: String) { storage.withLock { $0.append(line) } }
    /// A snapshot of the lines.
    var lines: [String] { storage.withLock { $0 } }
}
