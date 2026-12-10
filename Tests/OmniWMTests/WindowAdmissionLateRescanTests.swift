// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class WindowAdmissionLateRescanTests: XCTestCase {
    private let pid: pid_t = 491_501

    func testExhaustedCreateKeepsRescanningItsAppWhileTheWindowStaysUntracked() async throws {
        let controller = WindowAdmissionTestSupport.controller()
        let handler = controller.axEventHandler
        defer {
            handler.cleanup()
            controller.layoutRefreshController.resetState()
        }
        let sleeper = installSleepers(handler)
        let windowId: UInt32 = 491_502
        seedFinalRetry(handler, windowId: windowId)
        controller.hasStartedServices = true
        controller.layoutRefreshController.layoutState.activeRefresh = nil

        XCTAssertFalse(handler.scheduleAdmissionRetry(
            windowId: windowId,
            expectedToken: WindowToken(pid: pid, windowId: Int(windowId)),
            reason: .axWindowMissing,
            trigger: .create
        ))
        XCTAssertEqual(handler.admissionRetryStateByWindowId[windowId]?.exhausted, true)
        await sleeper.waitForPendingSleeps(1)
        XCTAssertNil(controller.layoutRefreshController.layoutState.activeRefresh)

        sleeper.resumeNext()
        await sleeper.waitForPendingSleeps(1)

        let refresh = try XCTUnwrap(controller.layoutRefreshController.layoutState.activeRefresh)
        XCTAssertEqual(refresh.kind, .fullRescan)
        XCTAssertEqual(refresh.rescanScope, .targeted(appPIDs: [pid], nativeSpaceIds: []))
        XCTAssertEqual(
            sleeper.requestedDurations,
            Array(AXEventHandler.exhaustedAdmissionRescanDelays.prefix(2))
        )
    }

    func testLateRescansStopOnceNoUntrackedWindowIsLeft() async throws {
        let controller = WindowAdmissionTestSupport.controller()
        let handler = controller.axEventHandler
        defer {
            handler.cleanup()
            controller.layoutRefreshController.resetState()
        }
        let sleeper = installSleepers(handler)
        let windowId: UInt32 = 491_602
        seedFinalRetry(handler, windowId: windowId)
        controller.hasStartedServices = true
        controller.layoutRefreshController.layoutState.activeRefresh = nil
        XCTAssertFalse(handler.scheduleAdmissionRetry(
            windowId: windowId,
            expectedToken: WindowToken(pid: pid, windowId: Int(windowId)),
            reason: .factsDeferred,
            trigger: .create
        ))
        let rescans = try XCTUnwrap(handler.lifecycleQueries.exhaustedAdmissionRescans[pid])
        await sleeper.waitForPendingSleeps(1)

        handler.admissionRetryStateByWindowId[windowId] = nil
        sleeper.resumeNext()
        await rescans.value

        XCTAssertNil(controller.layoutRefreshController.layoutState.activeRefresh)
        XCTAssertNil(handler.lifecycleQueries.exhaustedAdmissionRescans[pid])
        XCTAssertEqual(sleeper.requestedDurations, [AXEventHandler.exhaustedAdmissionRescanDelays[0]])
    }

    func testTrackedWindowRetriesDoNotCountAsUntrackedAdmissions() {
        let controller = WindowAdmissionTestSupport.controller()
        let handler = controller.axEventHandler
        defer { handler.cleanup() }
        let token = WindowToken(pid: pid, windowId: 491_702)
        let axRef = AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: token.windowId)
        handler.admissionRetryStateByWindowId[UInt32(token.windowId)] = AdmissionRetryState(
            expectedToken: token, axRef: axRef, reason: .degenerateGeometry,
            attempt: AXEventHandler.createdWindowRetryLimit, generation: 1,
            trigger: .ruleReevaluation(token: token, axRef: axRef), exhausted: true, task: nil
        )

        XCTAssertFalse(handler.hasExhaustedUntrackedAdmission(pid: pid))
    }

    private func installSleepers(_ handler: AXEventHandler) -> ManualSleeper {
        let recheck = ManualSleeper()
        handler.lifecycleQueries.exhaustedRetryRecheckSleeper = { try await recheck.sleep(for: $0) }
        let rescan = ManualSleeper()
        handler.lifecycleQueries.exhaustedAdmissionRescanSleeper = { try await rescan.sleep(for: $0) }
        return rescan
    }

    private func seedFinalRetry(_ handler: AXEventHandler, windowId: UInt32) {
        handler.admissionRetryStateByWindowId[windowId] = AdmissionRetryState(
            expectedToken: WindowToken(pid: pid, windowId: Int(windowId)), axRef: nil,
            reason: .axWindowMissing, attempt: AXEventHandler.createdWindowRetryLimit,
            generation: UInt64(windowId), trigger: .create, exhausted: false, task: nil
        )
    }
}
