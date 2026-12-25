// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
@testable import OmniWM
import XCTest

@MainActor
final class ScratchpadAboveTilesTests: XCTestCase {
    private enum Operation: Equatable {
        case focus(WindowToken)
        case raise(pid_t)
    }

    private final class Recorder {
        var operations: [Operation] = []
        var coveredWindowIds: Set<UInt32> = []
        var frontmostPID: pid_t?
        var mouseDown = false
        var pendingPasses: [@MainActor () -> Void] = []
        var pendingContinuations: [@MainActor () -> Void] = []
        var pendingTimeouts: [@MainActor () -> Void] = []
        var pendingCoverRemovals: [@MainActor () -> Void] = []
        var onScreenWindows: [[String: Any]] = []
        var covers: [[UInt32]] = []
        var hiddenCovers = 0
        var now = ContinuousClock().now
    }

    private struct Fixture {
        let controller: WMController
        let workspaceId: WorkspaceDescriptor.ID
        let recorder: Recorder
    }

    func testCoveredScratchpadWindowsExcludeTheTileAppUncoveredWindowsAndOrdinaryFloats() throws {
        let fixture = try makeFixture()
        _ = addWindow(pid: 830_001, windowId: 830_101, fixture: fixture)
        let covered = addWindow(pid: 830_002, windowId: 830_102, fixture: fixture, mode: .floating)
        _ = addWindow(pid: 830_003, windowId: 830_103, fixture: fixture, mode: .floating)
        let tileAppFloat = addWindow(pid: 830_001, windowId: 830_104, fixture: fixture, mode: .floating)
        let ordinaryFloat = addWindow(
            pid: 830_005, windowId: 830_105, fixture: fixture, mode: .floating, inScratchpad: false
        )
        fixture.recorder.coveredWindowIds = Set([covered, tileAppFloat, ordinaryFloat].map { UInt32($0.windowId) })

        XCTAssertEqual(fixture.controller.scratchpadWindowsCoveredByTiles(excludingPID: 830_001), [covered])

        fixture.controller.workspaceManager.setRevealedScratchpad(nil)
        XCTAssertEqual(fixture.controller.scratchpadWindowsCoveredByTiles(excludingPID: 830_001), [])
    }

    func testAnOrdinaryFloatIsLeftBehindTheTileAndStartsNoPass() throws {
        let fixture = try makeFixture()
        let tile = addWindow(pid: 830_061, windowId: 830_161, fixture: fixture)
        let float = addWindow(
            pid: 830_062, windowId: 830_162, fixture: fixture, mode: .floating, inScratchpad: false
        )
        focusTile(tile, fixture: fixture)
        fixture.recorder.coveredWindowIds = [UInt32(float.windowId)]

        fixture.controller.scheduleScratchpadAboveTiles()

        XCTAssertTrue(fixture.recorder.pendingPasses.isEmpty)
        XCTAssertTrue(fixture.recorder.operations.isEmpty)
    }

    func testRaisesCoveredFloatThenRefocusesTheTileWithoutRaisingIt() throws {
        let fixture = try makeFixture()
        let tile = addWindow(pid: 830_011, windowId: 830_111, fixture: fixture)
        let float = addWindow(pid: 830_012, windowId: 830_112, fixture: fixture, mode: .floating)
        focusTile(tile, fixture: fixture)
        fixture.recorder.coveredWindowIds = [UInt32(float.windowId), UInt32(tile.windowId)]

        fixture.controller.scheduleScratchpadAboveTiles()
        runAll(\.pendingPasses, fixture)

        XCTAssertEqual(fixture.recorder.operations, [.focus(float), .raise(float.pid)])
        XCTAssertTrue(fixture.controller.scratchpadAboveTiles.isRestacking)

        fixture.controller.scheduleScratchpadAboveTiles()
        XCTAssertTrue(fixture.recorder.pendingPasses.isEmpty, "no new pass while the plan runs")

        confirm(float, fixture: fixture)
        runAll(\.pendingContinuations, fixture)

        XCTAssertEqual(fixture.recorder.operations, [.focus(float), .raise(float.pid), .focus(tile)])

        confirm(tile, fixture: fixture)
        runAll(\.pendingContinuations, fixture)
        XCTAssertFalse(fixture.controller.scratchpadAboveTiles.isRestacking)
    }

    func testWaitsForTheMouseButtonAndSkipsWhenNothingIsCovered() throws {
        let fixture = try makeFixture()
        let tile = addWindow(pid: 830_021, windowId: 830_121, fixture: fixture)
        let float = addWindow(pid: 830_022, windowId: 830_122, fixture: fixture, mode: .floating)
        focusTile(tile, fixture: fixture)

        fixture.recorder.mouseDown = true
        fixture.controller.scheduleScratchpadAboveTiles()
        runAll(\.pendingPasses, fixture)
        XCTAssertEqual(fixture.recorder.pendingPasses.count, 1, "the pass waits for the button release")
        XCTAssertTrue(fixture.recorder.operations.isEmpty)

        fixture.recorder.mouseDown = false
        runAll(\.pendingPasses, fixture)
        XCTAssertTrue(fixture.recorder.operations.isEmpty, "an uncovered float stays put")
        XCTAssertFalse(fixture.controller.scratchpadAboveTiles.isRestacking)
        _ = float
    }

    func testAppActivationStartsAPassThatWaitsForFocusToSettleOnATile() throws {
        let fixture = try makeFixture()
        let tile = addWindow(pid: 830_041, windowId: 830_141, fixture: fixture)
        let float = addWindow(pid: 830_042, windowId: 830_142, fixture: fixture, mode: .floating)
        fixture.recorder.coveredWindowIds = [UInt32(float.windowId), UInt32(tile.windowId)]
        XCTAssertTrue(fixture.controller.workspaceManager.confirmManagedFocus(
            tile,
            in: fixture.workspaceId,
            activateWorkspaceOnMonitor: false
        ))
        fixture.recorder.frontmostPID = float.pid

        fixture.controller.scratchpadAboveTiles.noteAppActivation(
            pid: tile.pid,
            source: .workspaceDidActivateApplication
        )
        runAll(\.pendingPasses, fixture)
        XCTAssertEqual(fixture.recorder.pendingPasses.count, 1, "the tile's app is not frontmost yet")
        XCTAssertTrue(fixture.recorder.operations.isEmpty)

        fixture.recorder.frontmostPID = tile.pid
        runAll(\.pendingPasses, fixture)
        XCTAssertEqual(fixture.recorder.operations, [.focus(float), .raise(float.pid)])
    }

    func testPassEndsWithoutRetriesWhenAFloatingWindowHasFocus() throws {
        let fixture = try makeFixture()
        _ = addWindow(pid: 830_051, windowId: 830_151, fixture: fixture)
        let float = addWindow(pid: 830_052, windowId: 830_152, fixture: fixture, mode: .floating)
        focusTile(float, fixture: fixture)
        fixture.recorder.coveredWindowIds = [UInt32(float.windowId)]

        fixture.controller.scheduleScratchpadAboveTiles()
        runAll(\.pendingPasses, fixture)

        XCTAssertTrue(fixture.recorder.pendingPasses.isEmpty)
        XCTAssertTrue(fixture.recorder.operations.isEmpty)
    }

    func testStalledStepReturnsFocusToTheTile() throws {
        let fixture = try makeFixture()
        let tile = addWindow(pid: 830_031, windowId: 830_131, fixture: fixture)
        let float = addWindow(pid: 830_032, windowId: 830_132, fixture: fixture, mode: .floating)
        focusTile(tile, fixture: fixture)
        fixture.recorder.coveredWindowIds = [UInt32(float.windowId), UInt32(tile.windowId)]

        fixture.controller.scheduleScratchpadAboveTiles()
        runAll(\.pendingPasses, fixture)
        runAll(\.pendingTimeouts, fixture)

        XCTAssertFalse(fixture.controller.scratchpadAboveTiles.isRestacking)
        XCTAssertEqual(fixture.recorder.operations.last, .focus(tile))
    }

    func testAPressOnATileKeepsTheScratchpadPictureUpUntilTheWindowIsBackOnTop() throws {
        let fixture = try makeFixture()
        let restack = fixture.controller.scratchpadAboveTiles
        let tile = addWindow(pid: 830_071, windowId: 830_171, fixture: fixture)
        let float = addWindow(pid: 830_072, windowId: 830_172, fixture: fixture, mode: .floating)
        focusTile(tile, fixture: fixture)

        fixture.recorder.onScreenWindows = [
            onScreenWindow(float.windowId, CGRect(x: 100, y: 100, width: 200, height: 300)),
            onScreenWindow(tile.windowId, CGRect(x: 0, y: 0, width: 1000, height: 1000))
        ]

        restack.coverScratchpad(beforePressAt: CGPoint(x: 800, y: 500))

        XCTAssertEqual(fixture.recorder.covers, [[UInt32(float.windowId)]])

        runAll(\.pendingPasses, fixture)
        XCTAssertTrue(fixture.recorder.pendingCoverRemovals.isEmpty, "the app may still raise the tile")
        XCTAssertEqual(fixture.recorder.pendingPasses.count, 1)

        fixture.recorder.coveredWindowIds = [UInt32(float.windowId)]
        runAll(\.pendingPasses, fixture)
        XCTAssertTrue(restack.isRestacking)
        confirm(float, fixture: fixture)
        fixture.recorder.coveredWindowIds = []
        runAll(\.pendingContinuations, fixture)
        confirm(tile, fixture: fixture)
        fixture.recorder.now += .seconds(1)
        runAll(\.pendingContinuations, fixture)

        XCTAssertFalse(restack.isRestacking)
        XCTAssertEqual(fixture.recorder.hiddenCovers, 0)
        runAll(\.pendingCoverRemovals, fixture)
        XCTAssertEqual(fixture.recorder.hiddenCovers, 1)
    }

    func testOnlyAPressOnATileOfAnotherAppCoversTheScratchpad() throws {
        let fixture = try makeFixture()
        let restack = fixture.controller.scratchpadAboveTiles
        let tile = addWindow(pid: 830_081, windowId: 830_181, fixture: fixture)
        let sameAppTile = addWindow(pid: 830_082, windowId: 830_182, fixture: fixture)
        let float = addWindow(pid: sameAppTile.pid, windowId: 830_183, fixture: fixture, mode: .floating)

        let onTile = CGPoint(x: 800, y: 500)
        fixture.recorder.onScreenWindows = [
            onScreenWindow(9, CGRect(x: 0, y: 0, width: 3000, height: 1000), layer: 25),
            onScreenWindow(float.windowId, CGRect(x: 900, y: 100, width: 200, height: 300)),
            onScreenWindow(tile.windowId, CGRect(x: 0, y: 0, width: 1000, height: 1000)),
            onScreenWindow(sameAppTile.windowId, CGRect(x: 1000, y: 0, width: 1000, height: 1000))
        ]

        restack.coverScratchpad(beforePressAt: CGPoint(x: 950, y: 200))
        restack.coverScratchpad(beforePressAt: CGPoint(x: 1500, y: 500))
        restack.coverScratchpad(beforePressAt: CGPoint(x: 2500, y: 500))
        XCTAssertTrue(fixture.recorder.covers.isEmpty)

        restack.coverScratchpad(beforePressAt: onTile)
        XCTAssertEqual(fixture.recorder.covers.count, 1)

        fixture.controller.workspaceManager.setRevealedScratchpad(nil)
        XCTAssertEqual(fixture.recorder.hiddenCovers, 1, "hiding the slot takes the picture away at once")
        restack.coverScratchpad(beforePressAt: onTile)
        XCTAssertEqual(fixture.recorder.covers.count, 1)
    }

    func testCoverTargetsAreTheMembersOverTheTileWithNothingElseOnTop() {
        let tile = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let member = CGRect(x: 100, y: 100, width: 200, height: 300)
        let hidden = CGRect(x: 600, y: 600, width: 200, height: 200)
        let targets = ScratchpadCoverTarget.targets(
            tileId: 1,
            memberIds: [2, 3, 4],
            inFrontToBack: [
                onScreenWindow(9, tile, layer: 25), onScreenWindow(8, hidden), onScreenWindow(3, hidden),
                onScreenWindow(2, member), onScreenWindow(4, tile.offsetBy(dx: 2000, dy: 0)), onScreenWindow(1, tile)
            ]
        )
        XCTAssertEqual(targets, [ScratchpadCoverTarget(windowId: 2, frame: member)])
        XCTAssertEqual(
            ScratchpadCoverTarget.targets(tileId: 1, memberIds: [2], inFrontToBack: [onScreenWindow(1, tile)]), []
        )
    }

    private func onScreenWindow(_ id: Int, _ frame: CGRect, layer: Int = 0) -> [String: Any] {
        [
            kCGWindowNumber as String: UInt32(id),
            kCGWindowLayer as String: layer,
            kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary
        ]
    }

    func testTheShortcutHidesASlotInPlainViewAndBringsForwardACoveredOne() throws {
        let fixture = try makeFixture()
        let tile = addWindow(pid: 830_091, windowId: 830_191, fixture: fixture)
        let float = addWindow(pid: 830_092, windowId: 830_192, fixture: fixture, mode: .floating)
        focusTile(tile, fixture: fixture)
        let members = fixture.controller.scratchpadEntries(in: 1)

        XCTAssertFalse(fixture.controller.scratchpadToggleBringsForward(members))
        fixture.recorder.coveredWindowIds = [UInt32(float.windowId)]
        XCTAssertTrue(fixture.controller.scratchpadToggleBringsForward(members))
    }

    private func makeFixture() throws -> Fixture {
        let recorder = Recorder()
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMScratchpadAboveTilesTests",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    recorder.operations.append(.focus(WindowToken(pid: pid, windowId: Int(windowId))))
                },
                raiseWindow: { element in
                    var pid: pid_t = 0
                    AXUIElementGetPid(element, &pid)
                    recorder.operations.append(.raise(pid))
                },
                hasOverlappingWindowsAbove: { windowId, _, _ in recorder.coveredWindowIds.contains(windowId) }
            )
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.hasStartedServices = true
        controller.axEventHandler.frontmostApplicationPIDProvider = { recorder.frontmostPID }
        let restack = controller.scratchpadAboveTiles
        restack.windowRanksFrontToBack = { [:] }
        restack.isLeftMouseButtonDown = { recorder.mouseDown }
        restack.schedulePass = { _, pass in recorder.pendingPasses.append(pass) }
        restack.scheduleContinuation = { recorder.pendingContinuations.append($0) }
        restack.scheduleStepTimeout = { recorder.pendingTimeouts.append($0) }
        restack.scheduleCoverRemoval = { recorder.pendingCoverRemovals.append($0) }
        restack.onScreenWindowsFrontToBack = { recorder.onScreenWindows }
        restack.showCover = { targets in
            recorder.covers.append(targets.map(\.windowId))
            return true
        }
        restack.hideCover = { recorder.hiddenCovers += 1 }
        restack.now = { recorder.now }
        addTeardownBlock { @MainActor in controller.hasStartedServices = false }
        return Fixture(controller: controller, workspaceId: workspaceId, recorder: recorder)
    }

    private func addWindow(
        pid: pid_t,
        windowId: Int,
        fixture: Fixture,
        mode: TrackedWindowMode = .tiling,
        inScratchpad: Bool = true
    ) -> WindowToken {
        let manager = fixture.controller.workspaceManager
        let token = manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: fixture.workspaceId,
            mode: mode
        )
        if mode == .floating, inScratchpad {
            manager.setScratchpadMembership(token, to: 1)
            manager.setRevealedScratchpad(1)
        }
        return token
    }

    private func focusTile(_ tile: WindowToken, fixture: Fixture) {
        XCTAssertTrue(fixture.controller.workspaceManager.confirmManagedFocus(
            tile,
            in: fixture.workspaceId,
            activateWorkspaceOnMonitor: false
        ))
        fixture.recorder.frontmostPID = tile.pid
    }

    private func confirm(_ token: WindowToken, fixture: Fixture) {
        fixture.recorder.frontmostPID = token.pid
        guard let request = fixture.controller.intentLedger.confirmManagedRequest(
            token: token,
            source: .workspaceDidActivateApplication
        ) else {
            return XCTFail("expected a pending focus request for \(token)")
        }
        fixture.controller.scratchpadAboveTiles.noteAppActivation(
            pid: token.pid,
            source: .workspaceDidActivateApplication
        )
        fixture.controller.scratchpadAboveTiles.continuePlan(after: request)
    }

    private func runAll(_ queue: ReferenceWritableKeyPath<Recorder, [@MainActor () -> Void]>, _ fixture: Fixture) {
        let work = fixture.recorder[keyPath: queue]
        fixture.recorder[keyPath: queue] = []
        work.forEach { $0() }
    }
}
