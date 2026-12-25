// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
@testable import OmniWM
import XCTest

@MainActor
final class ScratchpadMotionTests: XCTestCase {
    private final class Recorder {
        var windows: [[String: Any]] = []
        var played: [ScratchpadMotionPhase] = []
        var playedTokens: [WindowToken] = []
        var fadedOut: [WindowToken] = []
        var removed: [WindowToken] = []
        var hasPicture = true
        var scheduled: [(seconds: Double, action: @MainActor () -> Void)] = []
    }

    private struct Fixture {
        let controller: WMController
        let workspaceId: WorkspaceDescriptor.ID
        let recorder: Recorder

        @MainActor var motion: ScratchpadMotionController {
            controller.layoutRefreshController.scratchpadMotion
        }
    }

    private let frame = CGRect(x: 100, y: 100, width: 200, height: 300)
    private let tileFrame = CGRect(x: 0, y: 0, width: 1000, height: 1000)

    func testHidingPlaysEachVisibleWindowBackToFrontAndRemovesItsPictureAfterwards() throws {
        let fixture = try makeFixture()
        let front = addWindow(840_101, fixture)
        let back = addWindow(840_102, fixture)
        let parked = addWindow(840_103, fixture)
        fixture.controller.workspaceManager.setHiddenState(scratchpadHiddenState(), for: parked)
        fixture.recorder.windows = [
            window(9, tileFrame, layer: 25), window(front.windowId, frame), window(back.windowId, frame),
            window(parked.windowId, frame), window(1, tileFrame)
        ]

        fixture.motion.hide(entries([front, back, parked], fixture))

        XCTAssertEqual(fixture.recorder.played, [.hide, .hide])
        XCTAssertEqual(fixture.recorder.playedTokens, [back, front])
        XCTAssertTrue(fixture.recorder.removed.isEmpty)
        runScheduled(fixture)
        XCTAssertEqual(fixture.recorder.removed, [back, front])
    }

    func testHidingAWindowUnderAnotherOneOrWithAnimationsOffPlaysNothing() throws {
        let fixture = try makeFixture()
        let token = addWindow(840_111, fixture)
        fixture.recorder.windows = [window(1, tileFrame), window(token.windowId, frame)]
        fixture.motion.hide(entries([token], fixture))
        XCTAssertTrue(fixture.recorder.played.isEmpty)

        fixture.recorder.windows.reverse()
        fixture.controller.motionPolicy.animationsEnabled = false
        fixture.motion.hide(entries([token], fixture))
        XCTAssertNil(fixture.motion.reveal(token, at: frame))
        XCTAssertTrue(fixture.recorder.played.isEmpty)
    }

    func testARevealWaitsForThePictureOnlyWhenNoTileHidesTheWindow() throws {
        let fixture = try makeFixture()
        let token = addWindow(840_121, fixture)

        fixture.recorder.windows = [window(1, tileFrame), window(token.windowId, frame)]
        XCTAssertEqual(fixture.motion.reveal(token, at: appKit(frame)), 0)

        fixture.recorder.windows.reverse()
        XCTAssertGreaterThan(try XCTUnwrap(fixture.motion.reveal(token, at: appKit(frame))), 0)

        fixture.recorder.hasPicture = false
        XCTAssertNil(fixture.motion.reveal(token, at: appKit(frame)))
    }

    func testTheRevealPictureStaysUntilTheWindowIsOnTop() throws {
        let fixture = try makeFixture()
        let token = addWindow(840_131, fixture)
        fixture.recorder.windows = [window(1, tileFrame), window(token.windowId, frame)]
        XCTAssertNotNil(fixture.motion.reveal(token, at: appKit(frame)))

        runScheduled(fixture)
        runScheduled(fixture)
        XCTAssertTrue(fixture.recorder.fadedOut.isEmpty)

        fixture.recorder.windows.reverse()
        runScheduled(fixture)
        XCTAssertEqual(fixture.recorder.fadedOut, [token])
        XCTAssertTrue(fixture.recorder.removed.isEmpty)
        runScheduled(fixture)
        XCTAssertEqual(fixture.recorder.removed, [token])
        XCTAssertTrue(fixture.recorder.scheduled.isEmpty)
    }

    func testARevealPictureNeverOutlivesAWindowThatDoesNotCome() throws {
        let fixture = try makeFixture()
        let token = addWindow(840_141, fixture)
        XCTAssertNotNil(fixture.motion.reveal(token, at: appKit(frame)))

        for _ in 0 ..< 40 {
            runScheduled(fixture)
        }

        XCTAssertEqual(fixture.recorder.removed, [token])
        XCTAssertTrue(fixture.recorder.scheduled.isEmpty)
    }

    func testHidingDuringARevealTurnsThePictureAround() throws {
        let fixture = try makeFixture()
        let token = addWindow(840_151, fixture)
        fixture.controller.workspaceManager.setHiddenState(scratchpadHiddenState(), for: token)
        XCTAssertNotNil(fixture.motion.reveal(token, at: appKit(frame)))

        fixture.motion.hide(entries([token], fixture))

        XCTAssertEqual(fixture.recorder.played, [.reveal, .hide])
        XCTAssertTrue(fixture.recorder.removed.isEmpty)
        runScheduled(fixture)
        XCTAssertEqual(fixture.recorder.removed, [token], "the reveal's own ending no longer counts")
        XCTAssertTrue(fixture.recorder.fadedOut.isEmpty)
    }

    func testAPressDuringTheWaitCancelsTheWindowMove() throws {
        let fixture = try makeFixture()
        let token = addWindow(840_161, fixture)
        let manager = fixture.controller.workspaceManager
        let monitor = try XCTUnwrap(manager.monitor(for: fixture.workspaceId))
        manager.updateFloatingGeometry(frame: frame, for: token, referenceMonitor: monitor, restoreToFloating: true)
        manager.setHiddenState(scratchpadHiddenState(), for: token)
        manager.setRevealedScratchpad(nil)
        let refresh = fixture.controller.layoutRefreshController

        XCTAssertEqual(fixture.controller.toggleScratchpad(1), .executed)
        XCTAssertEqual(fixture.recorder.played, [.reveal])
        XCTAssertTrue(refresh.hasPendingRevealTransaction(for: token.windowId))

        XCTAssertEqual(fixture.controller.toggleScratchpad(1), .executed)
        XCTAssertEqual(fixture.recorder.played, [.reveal, .hide])
        XCTAssertFalse(refresh.hasPendingRevealTransaction(for: token.windowId))
        runScheduled(fixture)
        XCTAssertFalse(refresh.hasPendingRevealTransaction(for: token.windowId))
        XCTAssertEqual(manager.hiddenState(for: token)?.isScratchpad, true)
        XCTAssertNil(manager.revealedScratchpadIndex())
    }

    private func makeFixture() throws -> Fixture {
        let recorder = Recorder()
        let controller = WindowAdmissionTestSupport.controller(prefix: "OmniWMScratchpadMotionTests")
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.motionPolicy.animationsEnabled = true
        let motion = controller.layoutRefreshController.scratchpadMotion
        motion.schedule = { recorder.scheduled.append(($0, $1)) }
        motion.onScreenWindowsFrontToBack = { recorder.windows }
        motion.play = { phase, token, _, _ in
            guard recorder.hasPicture else { return false }
            recorder.played.append(phase)
            recorder.playedTokens.append(token)
            return true
        }
        motion.fadeOut = { token, _ in recorder.fadedOut.append(token) }
        motion.remove = { recorder.removed.append($0) }
        return Fixture(controller: controller, workspaceId: workspaceId, recorder: recorder)
    }

    private func addWindow(_ windowId: Int, _ fixture: Fixture) -> WindowToken {
        let manager = fixture.controller.workspaceManager
        let pid = pid_t(windowId)
        let token = manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: fixture.workspaceId,
            mode: .floating
        )
        manager.setScratchpadMembership(token, to: 1)
        manager.setRevealedScratchpad(1)
        return token
    }

    private func entries(_ tokens: [WindowToken], _ fixture: Fixture) -> [WindowState] {
        tokens.compactMap { fixture.controller.workspaceManager.entry(for: $0) }
    }

    private func scratchpadHiddenState() -> HiddenState {
        HiddenState(proportionalPosition: .zero, referenceMonitorId: nil, reason: .scratchpad)
    }

    private func appKit(_ frame: CGRect) -> CGRect {
        ScreenCoordinateSpace.toAppKit(rect: frame)
    }

    private func window(_ id: Int, _ frame: CGRect, layer: Int = 0) -> [String: Any] {
        [
            kCGWindowNumber as String: UInt32(id),
            kCGWindowLayer as String: layer,
            kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary
        ]
    }

    private func runScheduled(_ fixture: Fixture) {
        let work = fixture.recorder.scheduled
        fixture.recorder.scheduled = []
        work.forEach { $0.action() }
    }
}
