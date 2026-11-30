import Foundation
import os

private let focusQueryGateLogger = Logger(
    subsystem: "com.local.glint",
    category: "FocusGate"
)

public final class FocusQueryGate: Sendable {
    private let trackingDepth = OSAllocatedUnfairLock(initialState: 0)

    public init() {}

    public var isTrackingMenu: Bool {
        trackingDepth.withLock { $0 > 0 }
    }

    public func beginTracking() {
        let started = trackingDepth.withLock {
            $0 += 1
            return $0 == 1
        }
        if started {
            focusQueryGateLogger.debug(
                "focus queries paused reason=menu-tracking"
            )
        }
    }

    public func endTracking() {
        let ended = trackingDepth.withLock {
            $0 = max(0, $0 - 1)
            return $0 == 0
        }
        if ended {
            focusQueryGateLogger.debug(
                "focus queries resumed reason=menu-tracking-ended"
            )
        }
    }
}
