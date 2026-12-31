import Foundation
import Observation

/// A multi-step operation shown in the task panel (fresh Xcode open, worktree creation).
@MainActor
@Observable
final class TaskRun: Identifiable {
    /// State of one step.
    enum StepState: Equatable {
        case pending
        case running
        case done(String?)
        case skipped(String)
        case failed(String)
    }

    /// One row in the panel.
    struct Step: Identifiable {
        /// Identity.
        let id = UUID()
        /// What the step does.
        var title: String
        /// Current state.
        var state: StepState = .pending
        /// When the step started running, for the elapsed timer.
        var startedAt: Date?
    }

    /// Identity.
    let id = UUID()
    /// Panel title.
    let title: String
    /// Steps in order.
    var steps: [Step]
    /// Recent output lines from the commands.
    private(set) var log: [String] = []
    /// `true` once the run succeeded, failed or was cancelled.
    private(set) var isFinished = false
    /// Failure message, if any.
    private(set) var failure: String?
    /// Offered after a failure, such as "Open anyway".
    var fallback: (title: String, action: @MainActor () -> Void)?
    /// The running work, so Cancel can stop it.
    var work: Task<Void, Never>?

    /// Maximum log lines kept.
    private let logLimit = 2_000

    /// Creates a run with step titles.
    init(title: String, steps: [String]) {
        self.title = title
        self.steps = steps.map { Step(title: $0) }
    }

    /// `true` while not finished.
    var isRunning: Bool { !isFinished }

    /// Appends output lines, trimming the oldest.
    func append(_ line: String) {
        log.append(line)
        if log.count > logLimit { log.removeFirst(log.count - logLimit) }
    }

    /// A thread-safe callback that forwards output lines to the log.
    var lineSink: @Sendable (String) -> Void {
        { [weak self] line in
            Task { @MainActor in self?.append(line) }
        }
    }

    /// Runs one step, recording its state. Rethrows failures after marking the step failed.
    func step<T>(_ index: Int, detail: ((T) -> String?)? = nil, _ body: () async throws -> T) async throws -> T {
        steps[index].state = .running
        steps[index].startedAt = .now
        do {
            let value = try await body()
            steps[index].state = .done(detail?(value))
            return value
        } catch {
            steps[index].state = .failed(error.localizedDescription)
            throw error
        }
    }

    /// Marks a step as skipped with a reason.
    func skip(_ index: Int, reason: String) {
        steps[index].state = .skipped(reason)
    }

    /// Marks the run as finished, successfully or not.
    func finish(failure: String? = nil) {
        if let failure {
            self.failure = failure
            for index in steps.indices where steps[index].state == .pending || steps[index].state == .running {
                steps[index].state = steps[index].state == .running ? .failed(failure) : .pending
            }
        }
        isFinished = true
    }

    /// Stops the work; the running command is terminated.
    func cancel() {
        work?.cancel()
    }
}
