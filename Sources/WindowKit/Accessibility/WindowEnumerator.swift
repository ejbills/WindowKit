import ApplicationServices
import Cocoa

public struct WindowEnumerator {
    static let minimumWindowSize = CGSize(width: 100, height: 100)

    public init() {}

    public func enumerateWindows(forPID pid: pid_t, seeking: Set<CGWindowID> = []) -> [AXUIElement] {
        AXUIElement.allWindows(forPID: pid, seeking: seeking)
    }

    public func cgDescriptors(forPID pid: pid_t) -> [CGWindowDescriptor] {
        cgWindowDescriptors(forPID: pid)
    }

    public struct ResolvedWindowID {
        public let windowID: CGWindowID
        /// True when `_AXUIElementGetWindow` supplied the ID directly (a live AX
        /// window), false when heuristics matched the element to a CG list entry
        /// by title/geometry — the only path a zombie CG entry can enter through.
        public let isAuthoritative: Bool
    }

    public func resolveWindowID(
        _ element: AXUIElement,
        candidates: [CGWindowDescriptor],
        excludedIDs: Set<CGWindowID> = []
    ) -> ResolvedWindowID? {
        if let windowID = axElementWindowID(element), windowID != 0 {
            return ResolvedWindowID(windowID: windowID, isAuthoritative: true)
        }

        return matchByHeuristics(element: element, candidates: candidates, excludedIDs: excludedIDs)
            .map { ResolvedWindowID(windowID: $0, isAuthoritative: false) }
    }

    private func matchByHeuristics(
        element: AXUIElement,
        candidates: [CGWindowDescriptor],
        excludedIDs: Set<CGWindowID>
    ) -> CGWindowID? {
        let axTitle = (try? element.title())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let axPosition = try? element.position()
        let axSize = try? element.size()

        let availableCandidates = candidates.filter { !excludedIDs.contains($0.windowID) }

        // Tier 1: Exact title match
        if !axTitle.isEmpty {
            if let match = availableCandidates.first(where: { candidate in
                let candidateTitle = candidate.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return candidateTitle == axTitle
            }) {
                return match.windowID
            }
        }

        // Tier 2: Geometry match (within tolerance)
        if let position = axPosition, let size = axSize, size != .zero {
            let tolerance: CGFloat = 2.0
            if let match = availableCandidates.first(where: { candidate in
                let bounds = candidate.bounds
                let positionMatch = abs(bounds.origin.x - position.x) <= tolerance &&
                                    abs(bounds.origin.y - position.y) <= tolerance
                let sizeMatch = abs(bounds.size.width - size.width) <= tolerance &&
                                abs(bounds.size.height - size.height) <= tolerance
                return positionMatch && sizeMatch
            }) {
                return match.windowID
            }
        }

        // Tier 3: Fuzzy title match
        if !axTitle.isEmpty {
            let lowercasedAXTitle = axTitle.lowercased()
            if let match = availableCandidates.first(where: { candidate in
                guard let candidateTitle = candidate.title?.lowercased() else { return false }
                return candidateTitle.contains(lowercasedAXTitle)
            }) {
                return match.windowID
            }
        }

        return nil
    }

    public func meetsDiscoveryCriteria(_ element: AXUIElement) -> Bool {
        guard let role = try? element.role(), role == kAXWindowRole as String else {
            return false
        }

        if let subrole = try? element.subrole() {
            let validSubroles = [kAXStandardWindowSubrole as String, kAXDialogSubrole as String]
            if !validSubroles.contains(subrole) {
                return false
            }
            if subrole == kAXDialogSubrole as String, isRemoteHostedSystemDialog(element) {
                Logger.debug("Rejecting remote-hosted system dialog", details: "pid=\((try? element.processID()) ?? 0)")
                return false
            }
        }

        if let size = try? element.size() {
            if size.width < Self.minimumWindowSize.width || size.height < Self.minimumWindowSize.height {
                return false
            }
        }

        if let position = try? element.position() {
            if !position.x.isFinite || !position.y.isFinite {
                return false
            }
        }

        return true
    }

    /// Whether a dialog window is a chromeless remote-hosted system surface drawn
    /// inside the app's own window — the macOS 27 Apple Intelligence / Siri input
    /// (content hosted by CampoRemoteService), and shapes like it. These are owned
    /// by the app process but are not app windows, so they must never be tracked
    /// or previewed. Detection requires all three: no close button, no title, and
    /// a top-level `AXHostingView` child (AppKit's NSRemoteView hosting marker).
    /// Real dialogs fail at least one gate — sandboxed Open/Save panels are
    /// remote-hosted but titled with window chrome, and NSAlerts are chromeless
    /// but render their content in-process.
    ///
    /// Do NOT detect this by comparing the child element's pid to the window's:
    /// `AXUIElementGetPid` resolves proxied children to the HOST app's pid (the
    /// remote pid appears only in the element token's description), so a pid
    /// comparison never fires (measured against the live Siri input).
    private func isRemoteHostedSystemDialog(_ element: AXUIElement) -> Bool {
        guard ((try? element.closeButton()) ?? nil) == nil else { return false }
        if let title = ((try? element.title()) ?? nil), !title.isEmpty { return false }
        guard let children = ((try? element.children()) ?? nil), !children.isEmpty else { return false }
        return children.contains { (try? $0.subrole()) == "AXHostingView" }
    }

    public func meetsDiscoveryCriteria(windowID: CGWindowID, descriptor: CGWindowDescriptor) -> Bool {
        if descriptor.bounds.size.width < Self.minimumWindowSize.width ||
           descriptor.bounds.size.height < Self.minimumWindowSize.height {
            return false
        }

        if descriptor.alpha <= 0.01 {
            return false
        }

        if !windowID.isAtNormalLevelOrAbove() {
            return false
        }

        return true
    }

    public func shouldAcceptWindow(
        element: AXUIElement,
        windowID: CGWindowID,
        hasAuthoritativeWindowID: Bool,
        descriptor: CGWindowDescriptor,
        app: NSRunningApplication,
        activeSpaces: Set<Int>,
        isScreenCaptureKitBacked: Bool,
        knownSpaces: Set<Int>? = nil
    ) -> Bool {
        let isOnScreen = descriptor.isOnScreen
        let isFullscreen = (try? element.isFullscreen()) ?? false
        let isMinimized = (try? element.isMinimized()) ?? false
        let windowSpaces = knownSpaces ?? Set(windowID.spaces())

        let isOnActiveSpace = !windowSpaces.isEmpty && !windowSpaces.isDisjoint(with: activeSpaces)

        // Ghost window detection
        let isGhostWindow = !isOnScreen && isOnActiveSpace && !isMinimized && !isFullscreen && !app.isHidden
        if isGhostWindow {
            Logger.debug("Rejecting ghost window", details: "id=\(windowID), app=\(app.localizedName ?? "?")")
            return false
        }

        if isOnScreen || isScreenCaptureKitBacked {
            return true
        }

        if app.isHidden || isFullscreen || isMinimized {
            return true
        }

        // Off-screen, unminimized, app visible: either a real window on another
        // Space or a zombie CG entry. CGS space bookkeeping cannot make that
        // call — it reports stale or empty space lists for other-Space windows
        // after login or a Dock restart, and rejecting on it dropped legitimate
        // windows until their app was next focused (cold-start discovery loss on
        // multi-Space setups). A live AX window is a real window; only
        // heuristic-matched entries stay subject to the space checks below.
        //
        // Ordering is the one signal that separates the two: a window on another
        // Space is ordered in, while a window its app created and never showed
        // (Termius' unopened Settings window, Teams' spare window) is not. Space
        // membership stays a second condition so a stale-but-shown window is kept.
        if windowSpaces.isEmpty, cgsWindowIsOrderedIn(cgsMainConnection(), windowID) == false {
            Logger.debug("Rejecting never-shown window", details: "id=\(windowID), app=\(app.localizedName ?? "?")")
            return false
        }

        if hasAuthoritativeWindowID {
            return true
        }

        if !windowSpaces.isEmpty && windowSpaces.isDisjoint(with: activeSpaces) {
            Logger.debug("Rejecting ghost window with stale space ID", details: "id=\(windowID), app=\(app.localizedName ?? "?")")
            return false
        }

        if (try? element.isMainWindow()) == true {
            return true
        }

        Logger.debug("Window rejected by acceptance criteria", details: "id=\(windowID), onScreen=\(isOnScreen), spaces=\(windowSpaces)")
        return false
    }

    /// Whether a cached window has since been ordered out by its app, which nothing else removes:
    /// the AX element stays valid for as long as the app lives, so a window accepted once during
    /// launch (Termius' unopened Settings window) would otherwise sit in the cache forever.
    public func isOrderedOutWindow(windowID: CGWindowID, element: AXUIElement, isOwnerHidden: Bool) -> Bool {
        guard !isOwnerHidden else { return false }
        guard Set(windowID.spaces()).isEmpty else { return false }
        guard cgsWindowIsOrderedIn(cgsMainConnection(), windowID) == false else { return false }

        do {
            let isMinimized = try element.isMinimized()
            let isFullscreen = try element.isFullscreen()
            return !isMinimized && !isFullscreen
        } catch {
            return false
        }
    }

    public func isValidElement(_ element: AXUIElement, isMinimized: Bool = false, isHidden: Bool = false) -> Bool {
        liveness(of: element, isMinimized: isMinimized, isHidden: isHidden) == .alive
    }

    /// `unresponsive`: the app hit the AX messaging timeout, so the window may still exist.
    /// `onSpace`: Accessibility no longer answers for the window, but the WindowServer still has it
    /// ordered in on a Space. A window that is closing stays ordered in until its animation ends.
    enum ElementLiveness {
        case alive
        case onSpace
        case gone
        case unresponsive
    }

    /// With `windowID`, a window the WindowServer still has ordered in on a Space is kept whatever
    /// Accessibility says: an app lists only the current Space's windows, and reads of the others fail
    /// while the display sleeps. A window its app closed without destroying keeps its Space but is ordered out.
    func liveness(
        of element: AXUIElement,
        windowID: CGWindowID? = nil,
        isMinimized: Bool = false,
        isHidden: Bool = false
    ) -> ElementLiveness {
        if isMinimized || isHidden { return .alive }

        do {
            if let _ = try element.position(), let _ = try element.size() {
                return .alive
            }
        } catch {
            return .unresponsive
        }

        if let windowID, !windowID.spaces().isEmpty, cgsWindowIsOrderedIn(cgsMainConnection(), windowID) != false {
            return .onSpace
        }

        do {
            guard let pid = try element.processID(),
                  let windows = try AXUIElement.application(pid: pid).windows()
            else { return .gone }

            if let elementWindowID = try? element.windowID(),
               windows.contains(where: { (try? $0.windowID()) == elementWindowID })
            {
                return .alive
            }
            return windows.contains(where: { CFEqual(element, $0) }) ? .alive : .gone
        } catch {
            Logger.debug("Window liveness unknown, app unresponsive", details: "\(error)")
            return .unresponsive
        }
    }
}

extension WindowEnumerator {
    public static func isFuzzyTitleMatch(_ title1: String, _ title2: String) -> Bool {
        let words1 = Set(title1.lowercased().split(separator: " "))
        let words2 = Set(title2.lowercased().split(separator: " "))
        guard !words1.isEmpty, !words2.isEmpty else { return false }

        let matchingWords = words1.intersection(words2)
        let matchPercentage = Double(matchingWords.count) / Double(max(words1.count, words2.count))

        return matchPercentage >= 0.9 ||
               title1.lowercased().contains(title2.lowercased()) ||
               title2.lowercased().contains(title1.lowercased())
    }
}
