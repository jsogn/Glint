import Foundation

@MainActor
protocol InputSourceReading: Sendable {
    func currentInputSource() -> ActiveInputSource
}

extension InputSourceMonitor: InputSourceReading {}

protocol FocusReading {
    func focusedApplicationProcessIdentifier() -> pid_t?
    func snapshot() -> FocusSnapshot?
    func snapshot(
        shouldAbort: @Sendable () -> Bool
    ) -> FocusSnapshot?
    func processFallbackSnapshot() -> FocusSnapshot?
    func processFallbackSnapshot(
        shouldAbort: @Sendable () -> Bool
    ) -> FocusSnapshot?
}

extension FocusReading {
    func focusedApplicationProcessIdentifier() -> pid_t? {
        nil
    }

    func snapshot(
        shouldAbort: @Sendable () -> Bool
    ) -> FocusSnapshot? {
        snapshot()
    }

    func processFallbackSnapshot() -> FocusSnapshot? {
        nil
    }

    func processFallbackSnapshot(
        shouldAbort: @Sendable () -> Bool
    ) -> FocusSnapshot? {
        processFallbackSnapshot()
    }
}

extension FocusMonitor: FocusReading {}

extension AXCandidateReader: AXCandidateReading {}
