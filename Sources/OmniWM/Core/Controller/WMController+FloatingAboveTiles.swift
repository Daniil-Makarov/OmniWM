// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

// Floating windows stay above tiles. macOS raises a tile on its own when the user clicks it, Cmd+Tabs to its app
// or picks it in the Dock, and OmniWM cannot stop that. Shortly afterwards every visible floating window that a
// tile now overlaps from above is raised back over the tiles with AXRaise, which reorders the window without
// activating its app, so focus stays on the tile.
//
// A floating window of the raised tile's app or of the frontmost app is left where the app put it: raising it
// would make it the app's main window and take keyboard focus from the tile the user just picked.
@MainActor
final class FloatingAboveTilesPass {
    // Waits for macOS to finish raising the tile the user picked before floating windows go back above it.
    var schedule: (@escaping @MainActor () -> Void) -> Void = { pass in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) {
            MainActor.assumeIsolated { pass() }
        }
    }

    var windowRanksFrontToBack: () -> [UInt32: Int] = { SkyLight.shared.onScreenWindowRanksFrontToBack() }

    private var isScheduled = false
    private var excludedPIDs: Set<pid_t> = []

    func request(excluding pid: pid_t, run: @escaping @MainActor (Set<pid_t>) -> Void) {
        excludedPIDs.insert(pid)
        guard !isScheduled else { return }
        isScheduled = true
        schedule { [weak self] in
            guard let self else { return }
            let excludedPIDs = excludedPIDs
            isScheduled = false
            self.excludedPIDs = []
            run(excludedPIDs)
        }
    }
}

extension WMController {
    func scheduleFloatingWindowsAboveTiles(raisedTilePID pid: pid_t) {
        floatingAboveTiles.request(excluding: pid) { [weak self] excludedPIDs in
            self?.raiseFloatingWindowsCoveredByTiles(excludingPIDs: excludedPIDs)
        }
    }

    func raiseFloatingWindowsCoveredByTiles(excludingPIDs: Set<pid_t> = []) {
        guard hasStartedServices, !isLockScreenActive, !isFrontmostAppLockScreen() else { return }
        let manager = workspaceManager
        var tileIds: Set<UInt32> = []
        var floatingEntries: [WindowState] = []
        for workspaceId in manager.visibleWorkspaceIds() {
            manager.windowQueries.forEachWindow(in: workspaceId, mode: .tiling) { entry in
                if let windowId = UInt32(exactly: entry.windowId) { tileIds.insert(windowId) }
            }
            floatingEntries += manager.floatingEntries(in: workspaceId).filter {
                manager.isFloatingWindowDisplayable($0)
            }
        }
        guard !tileIds.isEmpty, !floatingEntries.isEmpty else { return }

        var excludedPIDs = excludingPIDs
        if let frontmostPID = axEventHandler.frontmostApplicationPIDProvider() { excludedPIDs.insert(frontmostPID) }
        let covered = floatingEntries.filter { entry in
            guard !excludedPIDs.contains(entry.pid),
                  entry.axRef != nil,
                  !manager.isAppHidden(pid: entry.pid),
                  let windowId = UInt32(exactly: entry.windowId)
            else { return false }
            return windowFocusOperations.hasOverlappingWindowsAbove(windowId, tileIds, nil) == true
        }
        guard !covered.isEmpty else { return }

        for entry in orderedBackToFront(covered) {
            guard let axRef = entry.axRef else { continue }
            windowFocusOperations.raiseWindow(axRef.element)
        }
        surfaceReconciler.noteRestackOccurred()
    }

    // Raising the rearmost window first keeps the floating windows in the order they had among themselves.
    private func orderedBackToFront(_ entries: [WindowState]) -> [WindowState] {
        guard entries.count > 1 else { return entries }
        let ranks = floatingAboveTiles.windowRanksFrontToBack()
        return entries.enumerated().sorted { lhs, rhs in
            let lhsRank = UInt32(exactly: lhs.element.windowId).flatMap { ranks[$0] } ?? Int.max
            let rhsRank = UInt32(exactly: rhs.element.windowId).flatMap { ranks[$0] } ?? Int.max
            return lhsRank == rhsRank ? lhs.offset < rhs.offset : lhsRank > rhsRank
        }.map(\.element)
    }
}
