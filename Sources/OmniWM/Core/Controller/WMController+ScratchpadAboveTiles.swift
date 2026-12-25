// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

// The revealed scratchpad stays above tiles until it is toggled off. macOS raises a tile on its own when the user
// clicks it, Cmd+Tabs to its app or picks it in the Dock, and OmniWM cannot stop that. Shortly afterwards every
// window of the revealed slot that a tile now overlaps from above is brought back over the tiles. Other floating
// windows are left where macOS put them.
//
// WindowServer refuses to order another process's window, and AXRaise of a background app's window does not lift
// it over the frontmost app, so a scratchpad window can only come back on top through its app: it is focused with a
// raise, as a pointer hover would focus it, and focus then returns to the tile without a raise, which leaves the
// scratchpad window above. Each step waits for the activation to be confirmed before the next one starts.
//
// A scratchpad window of the focused tile's app is left where the app put it, and nothing happens while the mouse
// button is held, so a click or a drag on the tile is never interrupted.
//
// The trip under the tile and back would show as a flicker, so a press on a tile first puts a still picture of the
// scratchpad window over it, and the picture goes away once the window itself is back on top.
@MainActor
final class ScratchpadAboveTilesController {
    enum FocusSettlement: Equatable {
        case unsettled
        case elsewhere
        case tile(WindowToken)
    }

    private struct Plan {
        let id: UInt64
        let steps: [WindowToken]
        var nextStep = 0
        var pendingToken: WindowToken?
        var pendingRequestId: IntentID?
        var pendingActivationObserved = false
        var continuationScheduled = false
    }

    private weak var controller: WMController?
    private var isPassScheduled = false
    private var plan: Plan?
    private var generation: UInt64 = 0
    private var wantsPassAfterPlan = false
    private var isCovering = false
    private var coverGeneration: UInt64 = 0
    private var pressSettlesAt: ContinuousClock.Instant?
    private let cover = ScratchpadCover()

    // Looks again every few milliseconds until focus has settled on the tile, so the scratchpad window spends as
    // little time as possible under it; while the mouse button is held the pass only waits for its release.
    var schedulePass: (_ waitsForMouseRelease: Bool, @escaping @MainActor () -> Void) -> Void = { waits, pass in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(waits ? 50 : 15)) {
            MainActor.assumeIsolated { pass() }
        }
    }

    var scheduleContinuation: (@escaping @MainActor () -> Void) -> Void = { continuation in
        Task { @MainActor in
            await Task.yield()
            continuation()
        }
    }

    var scheduleStepTimeout: (@escaping @MainActor () -> Void) -> Void = { timeout in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(600)) {
            MainActor.assumeIsolated { timeout() }
        }
    }

    var scheduleCoverRemoval: (@escaping @MainActor () -> Void) -> Void = { removal in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) {
            MainActor.assumeIsolated { removal() }
        }
    }

    var onScreenWindowsFrontToBack: () -> [[String: Any]] = {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
    }

    lazy var showCover: ([ScratchpadCoverTarget]) -> Bool = { [cover] in cover.show($0) }
    lazy var hideCover: () -> Void = { [cover] in cover.hide() }
    var now: () -> ContinuousClock.Instant = { ContinuousClock().now }
    var isLeftMouseButtonDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    var windowRanksFrontToBack: () -> [UInt32: Int] = { SkyLight.shared.onScreenWindowRanksFrontToBack() }

    var isRestacking: Bool {
        plan != nil
    }

    init(controller: WMController) {
        self.controller = controller
    }

    func requestPass(settleAttempts: Int = 30, waitsForMouseRelease: Bool = false) {
        guard controller?.workspaceManager.revealedScratchpadIndex() != nil else {
            removeCover()
            return
        }
        guard plan == nil else {
            wantsPassAfterPlan = true
            return
        }
        guard !isPassScheduled else { return }
        isPassScheduled = true
        schedulePass(waitsForMouseRelease) { [weak self] in
            guard let self else { return }
            isPassScheduled = false
            if isLeftMouseButtonDown() {
                requestPass(settleAttempts: settleAttempts, waitsForMouseRelease: true)
            } else if !startPlanIfNeeded(), settleAttempts > 0 {
                requestPass(settleAttempts: settleAttempts - 1)
            } else if plan == nil {
                finishPass()
            }
        }
    }

    func coverScratchpad(beforePressAt quartzPoint: CGPoint) {
        guard let controller, controller.hasStartedServices,
              controller.workspaceManager.revealedScratchpadIndex() != nil
        else { return }
        let windows = onScreenWindowsFrontToBack()
        guard let tileId = ScratchpadCoverTarget.windowId(at: quartzPoint, inFrontToBack: windows),
              let tile = controller.workspaceManager.entry(forWindowId: Int(tileId)), tile.mode == .tiling
        else { return }
        let memberIds = controller.scratchpadWindowsKeptAboveTiles(excludingPID: tile.pid)
            .compactMap { UInt32(exactly: $0.windowId) }
        guard !memberIds.isEmpty else { return }
        coverGeneration &+= 1
        if !isCovering {
            let targets = ScratchpadCoverTarget.targets(
                tileId: tileId, memberIds: Set(memberIds), inFrontToBack: windows
            )
            let isShown = !targets.isEmpty && showCover(targets)
            MouseTrace.record("scratchpad cover tile=\(tileId) windows=\(targets.map(\.windowId)) shown=\(isShown)")
            guard isShown else { return }
        }
        isCovering = true
        pressSettlesAt = now() + .milliseconds(250)
        requestPass()
    }

    func removeCover() {
        coverGeneration &+= 1
        pressSettlesAt = nil
        guard isCovering else { return }
        isCovering = false
        hideCover()
    }

    // An app may raise its window a moment after a quick click, so a press is watched a little longer.
    private func finishPass() {
        if wantsPassAfterPlan || pressSettlesAt.map({ now() < $0 }) == true {
            wantsPassAfterPlan = false
            requestPass()
            return
        }
        pressSettlesAt = nil
        guard isCovering else { return }
        let generation = coverGeneration
        scheduleCoverRemoval { [weak self] in
            guard let self, generation == coverGeneration else { return }
            removeCover()
        }
    }

    // Returns false while focus is still on its way, so the pass looks again a little later.
    @discardableResult
    func startPlanIfNeeded() -> Bool {
        guard let controller, plan == nil else { return true }
        let tile: WindowToken
        switch controller.scratchpadRestackFocusSettlement() {
        case .unsettled: return false
        case .elsewhere: return true
        case let .tile(token): tile = token
        }
        let floats = controller.scratchpadWindowsCoveredByTiles(excludingPID: tile.pid)
        guard !floats.isEmpty else { return true }
        generation &+= 1
        plan = Plan(id: generation, steps: orderedBackToFront(floats) + [tile])
        advance(planId: generation)
        return true
    }

    func noteAppActivation(pid: pid_t, source: ActivationEventSource) {
        guard var plan else {
            requestPass()
            return
        }
        guard plan.pendingToken?.pid == pid else { return }
        if source == .workspaceDidActivateApplication {
            plan.pendingActivationObserved = true
            self.plan = plan
        }
        continueIfReady(planId: plan.id)
    }

    func continuePlan(after request: ManagedFocusRequest) {
        guard let plan, plan.pendingRequestId == request.requestId, plan.pendingToken == request.token else { return }
        continueIfReady(planId: plan.id)
    }

    private func advance(planId: UInt64) {
        guard let controller, var plan, plan.id == planId else { return }
        while plan.nextStep < plan.steps.count {
            let token = plan.steps[plan.nextStep]
            plan.nextStep += 1
            let isFloatStep = plan.nextStep < plan.steps.count
            guard controller.workspaceManager.entry(for: token) != nil,
                  let request = controller.focusWindow(token, origin: .pointerHover, raisesWindow: isFloatStep)
            else { continue }
            plan.pendingToken = token
            plan.pendingRequestId = request.requestId
            plan.pendingActivationObserved = controller.axEventHandler.frontmostApplicationPIDProvider() == token.pid
            plan.continuationScheduled = false
            self.plan = plan
            scheduleStepTimeout { [weak self] in
                self?.abandonStalledPlan(planId: planId, requestId: request.requestId)
            }
            return
        }
        self.plan = nil
        finishPass()
    }

    private func abandonStalledPlan(planId: UInt64, requestId: IntentID) {
        guard let stalled = plan, stalled.id == planId, stalled.pendingRequestId == requestId else { return }
        plan = nil
        defer { finishPass() }
        guard let controller, let tile = stalled.steps.last, stalled.pendingToken != tile,
              controller.workspaceManager.entry(for: tile) != nil
        else { return }
        controller.focusWindow(tile, origin: .pointerHover, raisesWindow: false)
    }

    private func continueIfReady(planId: UInt64) {
        guard let controller, var plan, plan.id == planId,
              !plan.continuationScheduled,
              plan.pendingActivationObserved,
              let pendingToken = plan.pendingToken,
              let requestId = plan.pendingRequestId,
              controller.intentLedger.intent(id: requestId)?.phase == .confirmed,
              controller.axEventHandler.frontmostApplicationPIDProvider() == pendingToken.pid
        else { return }
        plan.continuationScheduled = true
        self.plan = plan
        scheduleContinuation { [weak self] in
            guard let self, var current = self.plan, current.id == planId, current.pendingRequestId == requestId
            else { return }
            current.pendingToken = nil
            current.pendingRequestId = nil
            self.plan = current
            advance(planId: planId)
        }
    }

    private func orderedBackToFront(_ tokens: [WindowToken]) -> [WindowToken] {
        guard tokens.count > 1 else { return tokens }
        let ranks = windowRanksFrontToBack()
        return tokens.enumerated().sorted { lhs, rhs in
            let lhsRank = UInt32(exactly: lhs.element.windowId).flatMap { ranks[$0] } ?? Int.max
            let rhsRank = UInt32(exactly: rhs.element.windowId).flatMap { ranks[$0] } ?? Int.max
            return lhsRank == rhsRank ? lhs.offset < rhs.offset : lhsRank > rhsRank
        }.map(\.element)
    }
}

extension WMController {
    func scheduleScratchpadAboveTiles() {
        scratchpadAboveTiles.requestPass()
    }

    func scratchpadRestackFocusSettlement() -> ScratchpadAboveTilesController.FocusSettlement {
        guard hasStartedServices, !isLockScreenActive, !isFrontmostAppLockScreen() else { return .elsewhere }
        guard intentLedger.activeManagedRequest == nil,
              let token = workspaceManager.nativeManagedFocusToken,
              axEventHandler.frontmostApplicationPIDProvider() == token.pid
        else { return .unsettled }
        guard let entry = workspaceManager.entry(for: token),
              entry.mode == .tiling,
              workspaceManager.visibleWorkspaceIds().contains(entry.workspaceId)
        else { return .elsewhere }
        return .tile(token)
    }

    func scratchpadWindowsCoveredByTiles(excludingPID excludedPID: pid_t) -> [WindowToken] {
        let manager = workspaceManager
        guard manager.revealedScratchpadIndex() != nil else { return [] }
        let visibleWorkspaceIds = manager.visibleWorkspaceIds()
        var tileIds: Set<UInt32> = []
        for workspaceId in visibleWorkspaceIds {
            manager.windowQueries.forEachWindow(in: workspaceId, mode: .tiling) { entry in
                if let windowId = UInt32(exactly: entry.windowId) { tileIds.insert(windowId) }
            }
        }
        guard !tileIds.isEmpty else { return [] }
        return scratchpadWindowsKeptAboveTiles(excludingPID: excludedPID).filter { token in
            guard let windowId = UInt32(exactly: token.windowId) else { return false }
            return windowFocusOperations.hasOverlappingWindowsAbove(windowId, tileIds, nil) == true
        }
    }

    func scratchpadWindowsKeptAboveTiles(excludingPID excludedPID: pid_t) -> [WindowToken] {
        let manager = workspaceManager
        guard let index = manager.revealedScratchpadIndex() else { return [] }
        let visibleWorkspaceIds = manager.visibleWorkspaceIds()
        return scratchpadEntries(in: index).filter { entry in
            entry.pid != excludedPID
                && visibleWorkspaceIds.contains(entry.workspaceId)
                && manager.isFloatingWindowDisplayable(entry)
                && !manager.isAppHidden(pid: entry.pid)
        }.map(\.token)
    }

    func noteScratchpadRevealMayHaveChanged() {
        let isRevealed = workspaceManager.revealedScratchpadIndex() != nil
        if !isRevealed { scratchpadAboveTiles.removeCover() }
        mouseEventHandler.inputTapThread.updateFilterSnapshot { $0.hasRevealedScratchpad = isRevealed }
    }
}
