// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
@testable import OmniWM
import XCTest

@MainActor
final class FloatingAboveTilesTests: XCTestCase {
    private final class Recorder {
        var raisedPIDs: [pid_t] = []
        var coveredWindowIds: Set<UInt32> = []
        var coverageQueries: [(windowId: UInt32, candidates: Set<UInt32>)] = []
        var pendingPasses: [@MainActor () -> Void] = []
    }

    private struct Fixture {
        let controller: WMController
        let workspaceId: WorkspaceDescriptor.ID
        let recorder: Recorder
    }

    func testRaisesCoveredFloatingWindowsOfBackgroundAppsWithoutFocusing() throws {
        let fixture = try makeFixture()
        let tile = addWindow(pid: 830_001, windowId: 830_101, fixture: fixture)
        let covered = addWindow(pid: 830_002, windowId: 830_102, fixture: fixture, mode: .floating)
        _ = addWindow(pid: 830_003, windowId: 830_103, fixture: fixture, mode: .floating)
        fixture.recorder.coveredWindowIds = [UInt32(covered.windowId)]

        fixture.controller.raiseFloatingWindowsCoveredByTiles()

        XCTAssertEqual(fixture.recorder.raisedPIDs, [covered.pid])
        XCTAssertEqual(Set(fixture.recorder.coverageQueries.map(\.windowId)), [830_102, 830_103])
        XCTAssertTrue(fixture.recorder.coverageQueries.allSatisfy { $0.candidates == [UInt32(tile.windowId)] })
    }

    func testLeavesFloatingWindowsOfTheFrontmostAndRaisedTileAppsAlone() throws {
        let fixture = try makeFixture(frontmostPID: 830_011)
        _ = addWindow(pid: 830_012, windowId: 830_111, fixture: fixture)
        let frontmostFloat = addWindow(pid: 830_011, windowId: 830_112, fixture: fixture, mode: .floating)
        let tileAppFloat = addWindow(pid: 830_012, windowId: 830_113, fixture: fixture, mode: .floating)
        let otherFloat = addWindow(pid: 830_013, windowId: 830_114, fixture: fixture, mode: .floating)
        fixture.recorder.coveredWindowIds = Set([frontmostFloat, tileAppFloat, otherFloat].map { UInt32($0.windowId) })

        fixture.controller.scheduleFloatingWindowsAboveTiles(raisedTilePID: 830_012)
        runPendingPasses(fixture)

        XCTAssertEqual(fixture.recorder.raisedPIDs, [otherFloat.pid])
    }

    func testSchedulingCoalescesIntoOnePass() throws {
        let fixture = try makeFixture()
        _ = addWindow(pid: 830_021, windowId: 830_121, fixture: fixture)
        let float = addWindow(pid: 830_022, windowId: 830_122, fixture: fixture, mode: .floating)
        fixture.recorder.coveredWindowIds = [UInt32(float.windowId)]

        fixture.controller.scheduleFloatingWindowsAboveTiles(raisedTilePID: 830_021)
        fixture.controller.scheduleFloatingWindowsAboveTiles(raisedTilePID: 830_021)
        XCTAssertEqual(fixture.recorder.pendingPasses.count, 1)
        runPendingPasses(fixture)

        XCTAssertEqual(fixture.recorder.raisedPIDs, [float.pid])
        fixture.controller.scheduleFloatingWindowsAboveTiles(raisedTilePID: 830_022)
        runPendingPasses(fixture)
        XCTAssertEqual(fixture.recorder.raisedPIDs, [float.pid], "the raised tile's app keeps its own floats")
    }

    func testRaisesRearmostFloatingWindowFirst() throws {
        let fixture = try makeFixture()
        _ = addWindow(pid: 830_031, windowId: 830_131, fixture: fixture)
        let front = addWindow(pid: 830_032, windowId: 830_132, fixture: fixture, mode: .floating)
        let back = addWindow(pid: 830_033, windowId: 830_133, fixture: fixture, mode: .floating)
        fixture.recorder.coveredWindowIds = [UInt32(front.windowId), UInt32(back.windowId)]
        fixture.controller.floatingAboveTiles.windowRanksFrontToBack = { [830_131: 0, 830_132: 1, 830_133: 2] }

        fixture.controller.raiseFloatingWindowsCoveredByTiles()

        XCTAssertEqual(fixture.recorder.raisedPIDs, [back.pid, front.pid])
    }

    func testSkipsFloatingWindowsOnHiddenWorkspacesAndWithoutTiles() throws {
        let fixture = try makeFixture()
        let hiddenWorkspace = try XCTUnwrap(fixture.controller.workspaceManager.workspaceId(
            for: "2",
            createIfMissing: true
        ))
        let float = addWindow(pid: 830_041, windowId: 830_141, fixture: fixture, mode: .floating)
        fixture.recorder.coveredWindowIds = [UInt32(float.windowId)]

        fixture.controller.raiseFloatingWindowsCoveredByTiles()
        XCTAssertTrue(fixture.recorder.coverageQueries.isEmpty, "no tile on a visible workspace")

        _ = fixture.controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(830_042), windowId: 830_142),
            pid: 830_042,
            windowId: 830_142,
            to: hiddenWorkspace
        )
        fixture.controller.raiseFloatingWindowsCoveredByTiles()
        XCTAssertTrue(fixture.recorder.raisedPIDs.isEmpty)
    }

    private func makeFixture(frontmostPID: pid_t? = nil) throws -> Fixture {
        let recorder = Recorder()
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMFloatingAboveTilesTests",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in XCTFail("raising a float must not activate its app") },
                focusSpecificWindow: { _, _, _ in XCTFail("raising a float must not focus it") },
                raiseWindow: { element in
                    var pid: pid_t = 0
                    AXUIElementGetPid(element, &pid)
                    recorder.raisedPIDs.append(pid)
                },
                hasOverlappingWindowsAbove: { windowId, candidates, _ in
                    recorder.coverageQueries.append((windowId, candidates))
                    return recorder.coveredWindowIds.contains(windowId)
                }
            )
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.hasStartedServices = true
        controller.axEventHandler.frontmostApplicationPIDProvider = { frontmostPID }
        controller.floatingAboveTiles.windowRanksFrontToBack = { [:] }
        controller.floatingAboveTiles.schedule = { recorder.pendingPasses.append($0) }
        addTeardownBlock { @MainActor in controller.hasStartedServices = false }
        return Fixture(controller: controller, workspaceId: workspaceId, recorder: recorder)
    }

    private func addWindow(
        pid: pid_t,
        windowId: Int,
        fixture: Fixture,
        mode: TrackedWindowMode = .tiling
    ) -> WindowToken {
        fixture.controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: fixture.workspaceId,
            mode: mode
        )
    }

    private func runPendingPasses(_ fixture: Fixture) {
        let passes = fixture.recorder.pendingPasses
        fixture.recorder.pendingPasses.removeAll()
        passes.forEach { $0() }
    }
}
