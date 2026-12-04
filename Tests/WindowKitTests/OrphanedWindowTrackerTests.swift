import XCTest
@testable import WindowKit

// MARK: - Public surface

@MainActor
final class DockMinimizedPublicSurfaceTests: XCTestCase {
    func testTracksOrphanedMinimizedWindowsDefaultsTrue() {
        XCTAssertTrue(WindowKit.shared.tracksOrphanedMinimizedWindows)
    }

    func testOrphanedMinimizedWindowsStartsEmpty() {
        XCTAssertTrue(WindowKit.shared.orphanedMinimizedWindows.isEmpty)
    }

    func testRefreshWhenNotTrackingReturnsPromptly() async {
        await assertMainThreadResponsive(during: {
            await WindowKit.shared.refreshOrphanedMinimizedWindows()
        }, thresholdMs: 250)
    }

    func testRestoreUnknownIDIsNoOp() {
        // Must not crash when the id doesn't map to any live dock item.
        WindowKit.shared.restoreOrphanedMinimizedWindow(id: "win:999999999")
    }
}

// MARK: - Lifecycle (crash-free, main-thread safe)

@MainActor
final class DockMinimizedLifecycleTests: XCTestCase {
    func testStartThenStopIsCrashFree() async {
        let tracker = OrphanedWindowTracker()
        tracker.start()
        try? await Task.sleep(nanoseconds: 100_000_000)
        tracker.stop()
    }

    func testRapidStartStopDoesNotCrash() async {
        let tracker = OrphanedWindowTracker()
        for _ in 0..<20 { tracker.start(); tracker.stop() }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    func testRefreshAndRestoreAreMainThreadSafe() async {
        let tracker = OrphanedWindowTracker()
        tracker.start()
        await assertMainThreadResponsive(during: {
            tracker.refreshNow()
            tracker.restore(id: "win:1")
            try? await Task.sleep(nanoseconds: 200_000_000)
        }, thresholdMs: 250)
        tracker.stop()
    }
}

// MARK: - Model

final class DockMinimizedModelTests: XCTestCase {
    func testEqualityByIDAndTitle() {
        let a = DockMinimizedWindow(id: "win:1", windowID: 1, ownerPID: 10, title: "Doc", preview: nil)
        let b = DockMinimizedWindow(id: "win:1", windowID: 1, ownerPID: 10, title: "Doc", preview: nil)
        let c = DockMinimizedWindow(id: "win:1", windowID: 1, ownerPID: 10, title: "Other", preview: nil)
        let d = DockMinimizedWindow(id: "win:2", windowID: 2, ownerPID: 10, title: "Doc", preview: nil)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertNotEqual(a, d)
    }

    func testIdentifiableUsesStableID() {
        let w = DockMinimizedWindow(id: "dock:0:Untitled", windowID: nil, ownerPID: 10, title: "Untitled", preview: nil)
        XCTAssertEqual(w.id, "dock:0:Untitled")
        XCTAssertNil(w.windowID)
    }
}
