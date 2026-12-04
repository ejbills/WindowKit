import os
import XCTest
@testable import WindowKit

/// Fails when the main thread takes longer than `thresholdMs` to answer a heartbeat while `work` runs.
func assertMainThreadResponsive(
    during work: @escaping () async -> Void,
    thresholdMs: Double = 100,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    let heartbeatInterval: TimeInterval = 0.01 // 10ms heartbeat

    let missedBeats = OSAllocatedUnfairLock(initialState: 0)
    let worstResponseMs = OSAllocatedUnfairLock(initialState: 0.0)
    let done = OSAllocatedUnfairLock(initialState: false)

    let monitor = Thread {
        while !done.withLockUnchecked({ $0 }) {
            let pingStart = CFAbsoluteTimeGetCurrent()
            let sem = DispatchSemaphore(value: 0)

            DispatchQueue.main.async { sem.signal() }
            let result = sem.wait(timeout: .now() + thresholdMs / 1000.0)

            let elapsed = (CFAbsoluteTimeGetCurrent() - pingStart) * 1000
            worstResponseMs.withLockUnchecked { $0 = max($0, elapsed) }

            if result == .timedOut {
                missedBeats.withLockUnchecked { $0 += 1 }
            }

            Thread.sleep(forTimeInterval: heartbeatInterval)
        }
    }
    monitor.name = "MainThreadMonitor"
    monitor.start()

    await work()

    done.withLockUnchecked { $0 = true }
    try? await Task.sleep(nanoseconds: 50_000_000)

    let missed = missedBeats.withLockUnchecked { $0 }
    let worst = worstResponseMs.withLockUnchecked { $0 }

    XCTAssertEqual(
        missed, 0,
        "Main thread was blocked: \(missed) missed heartbeats, worst response \(String(format: "%.1f", worst))ms (threshold: \(thresholdMs)ms)",
        file: file, line: line
    )
}

/// A cached window for repository tests. Its Accessibility elements answer nothing unless `axElement` is given.
func makeMockWindow(
    id: CGWindowID,
    pid: pid_t,
    title: String? = nil,
    isMinimized: Bool = false,
    isHidden: Bool = false,
    creationTime: Date = Date(),
    axElement: AXUIElement? = nil
) -> CapturedWindow {
    let element = axElement ?? AXUIElementCreateSystemWide()
    return CapturedWindow(
        id: id,
        title: title ?? "Window \(id)",
        ownerBundleID: "com.test.app",
        ownerPID: pid,
        bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
        isMinimized: isMinimized,
        isFullscreen: false,
        isOwnerHidden: isHidden,
        isVisible: true,
        desktopSpace: 1,
        lastInteractionTime: Date(),
        creationTime: creationTime,
        axElement: element,
        appAxElement: element
    )
}
