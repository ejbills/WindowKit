import ApplicationServices
import Foundation
import os

/// Which processes have stopped answering Accessibility. A call to one waits out the whole messaging timeout
/// every time, so the first call that times out holds the process: later calls fail at once, and once the hold
/// lapses a short probe decides whether it is answering again.
public enum AXResponsiveness {
    static let timeoutThreshold: CFAbsoluteTime = 0.2
    static let holdInterval: CFAbsoluteTime = 1
    static let probeTimeout: Float = 0.25

    private struct Hold {
        var until: CFAbsoluteTime
        var isProbing = false
    }

    private enum Admission {
        case admit
        case refuse
        case probe
    }

    private static let holds = OSAllocatedUnfairLock(initialState: [pid_t: Hold]())

    /// Whether the process answers Accessibility right now: false while it is held, else decided by a probe.
    /// Blocks for up to `probeTimeout`. For work that waits on the process through another one, like the Dock
    /// asking an app for its menu.
    public static func isAnswering(pid: pid_t) -> Bool {
        switch admission(for: pid) {
        case .admit, .probe: probe(pid: pid)
        case .refuse: false
        }
    }

    /// Whether a call to the process may go ahead. The first caller after a hold lapses probes the process,
    /// and the others keep failing until that probe returns.
    static func admits(pid: pid_t) -> Bool {
        switch admission(for: pid) {
        case .admit: true
        case .refuse: false
        case .probe: probe(pid: pid)
        }
    }

    /// Holds the process when a call to it failed only after waiting out a messaging timeout. A process that
    /// is gone fails at once and is not held.
    static func note(_ result: AXError, from pid: pid_t, after elapsed: CFAbsoluteTime) {
        guard result == .cannotComplete, elapsed >= timeoutThreshold else { return }
        let until = CFAbsoluteTimeGetCurrent() + holdInterval
        holds.withLock { $0[pid] = Hold(until: until) }
        Logger.debug("AX held, process not answering", details: "pid=\(pid), waited=\(Int(elapsed * 1000))ms")
    }

    static func forget(pid: pid_t) {
        holds.withLock { _ = $0.removeValue(forKey: pid) }
    }

    private static func admission(for pid: pid_t) -> Admission {
        let now = CFAbsoluteTimeGetCurrent()
        return holds.withLock { holds in
            guard let hold = holds[pid] else { return .admit }
            if hold.isProbing || now < hold.until { return .refuse }
            holds[pid]?.isProbing = true
            return .probe
        }
    }

    private static func probe(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, probeTimeout)
        var role: AnyObject?
        let started = CFAbsoluteTimeGetCurrent()
        let result = AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role)
        let finished = CFAbsoluteTimeGetCurrent()
        let timedOut = result == .cannotComplete && finished - started >= timeoutThreshold
        holds.withLock { $0[pid] = timedOut ? Hold(until: finished + holdInterval) : nil }
        return !timedOut
    }
}
