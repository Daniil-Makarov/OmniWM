// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

// With `scratchpads.floatingWindowsSlot` set, a floating window that stands on its own (Calculator, System
// Settings) lives in that scratchpad slot instead of floating over one workspace. A window of an app that also
// has a tile belongs to the tile: it stays an ordinary floating window next to it, and dialogs never join.
extension WMController {
    var floatingWindowsSlot: ScratchpadIndex? {
        settings.scratchpadFloatingWindowsSlot.flatMap { ScratchpadIndex($0) }
    }

    func collectedScratchpadAdmission(
        for evaluation: WindowDecisionEvaluation,
        requestedMode: TrackedWindowMode
    ) -> ScratchpadAdmission? {
        guard requestedMode == .floating,
              let index = floatingWindowsSlot,
              !evaluation.appFullscreen,
              standsOnItsOwn(evaluation.facts),
              !hasTiledWindow(pid: evaluation.token.pid)
        else { return nil }
        return ScratchpadAdmission(index: index, fallbackMode: requestedMode, isCollected: true)
    }

    // An app can show a floating window before its first tile (a launcher, a window found first by a rescan).
    // Once the tile is there, the window leaves the slot and floats next to it.
    func releaseCollectedWindowsOfTiledApps() {
        guard !collectedScratchpadTokens.isEmpty else { return }
        var affectedWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
        for token in collectedScratchpadTokens {
            guard let entry = workspaceManager.entry(for: token),
                  let index = workspaceManager.scratchpadIndex(for: token),
                  index == floatingWindowsSlot
            else {
                collectedScratchpadTokens.remove(token)
                continue
            }
            guard hasTiledWindow(pid: token.pid), !isManagedWindowSuspendedForNativeFullscreen(token) else { continue }
            collectedScratchpadTokens.remove(token)
            workspaceManager.setManualLayoutOverride(nil, for: token)
            completeScratchpadMemberRelease(ScratchpadMemberRelease(token: token, previousOverride: nil))
            affectedWorkspaceIds.insert(entry.workspaceId)
        }
        guard !affectedWorkspaceIds.isEmpty else { return }
        layoutRefreshController.requestRelayout(
            reason: .windowRuleReevaluation,
            affectedWorkspaceIds: affectedWorkspaceIds
        )
    }

    // The float toggle moves a lone window into the slot and back out of it.
    func settleFloatingToggleInSlot(_ token: WindowToken, wasMember: Bool, arrivesQuietly: Bool) {
        guard let index = floatingWindowsSlot,
              let entry = workspaceManager.entry(for: token),
              entry.mode == .floating
        else { return }
        if wasMember {
            applyManagedWindowOverride(.forceTile, for: token, entry: entry, arrivesQuietly: arrivesQuietly)
            return
        }
        guard entry.axRef != nil, !hasTiledWindow(pid: token.pid) else { return }
        let frame = workspaceManager.floatingState(for: token)?.lastFrame
        ensureScratchpadMembership(
            token,
            in: index,
            observedFrame: frame,
            allowLiveFrameFallback: frame == nil,
            arrival: arrivesQuietly
                ? .quiet(previousFocusToken: workspaceManager.selectedManagedToken)
                : .focused
        )
    }

    func isParkedInScratchpad(_ token: WindowToken) -> Bool {
        guard let index = workspaceManager.scratchpadIndex(for: token),
              workspaceManager.hiddenState(for: token)?.isScratchpad == true
        else { return false }
        return workspaceManager.revealedScratchpadIndex() != index
    }

    private func hasTiledWindow(pid: pid_t) -> Bool {
        workspaceManager.entries(forPid: pid).contains { $0.mode == .tiling }
    }

    private func standsOnItsOwn(_ facts: WindowRuleFacts) -> Bool {
        facts.ax.subrole == kAXStandardWindowSubrole as String
            && facts.ax.hasCloseButton
            && facts.ax.isModal != true
            && facts.ax.appPolicy == .regular
            && (facts.windowServer?.parentId ?? 0) == 0
    }
}
