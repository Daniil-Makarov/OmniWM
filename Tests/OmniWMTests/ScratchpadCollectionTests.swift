// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class ScratchpadCollectionTests: XCTestCase {
    private static let bundleId = "org.example.scratchpad-collection"
    private static let windowServerFrame = CGRect(x: 240, y: 180, width: 800, height: 600)

    func testAFloatingWindowOnItsOwnJoinsTheSlotAndIsParkedUntilItIsFocused() throws {
        for focused in [false, true] {
            let fixture = try makeFixture()
            let manager = fixture.controller.workspaceManager
            let token = WindowToken(pid: 976_001, windowId: 976_101)

            try liveCreate(token, in: fixture, countsAsFocused: focused)
            if focused { try completeScratchpadFronting(in: fixture) }

            XCTAssertEqual(manager.entry(for: token)?.mode, .floating)
            XCTAssertEqual(manager.scratchpadIndex(for: token), 1)
            XCTAssertEqual(manager.revealedScratchpadIndex(), focused ? 1 : nil)
            XCTAssertEqual(manager.hiddenState(for: token)?.isScratchpad, focused ? nil : true)
        }
    }

    func testWithoutTheSettingFloatingWindowsStayOutOfTheSlots() throws {
        for slot in [nil, 0, 11] {
            let fixture = try makeFixture(slot: slot)
            let token = WindowToken(pid: 976_011, windowId: 976_111)

            try liveCreate(token, in: fixture)

            XCTAssertEqual(fixture.controller.workspaceManager.entry(for: token)?.mode, .floating)
            XCTAssertNil(fixture.controller.workspaceManager.scratchpadIndex(for: token))
        }
    }

    func testAFloatingWindowOfAnAppWithATileStaysNextToTheTile() throws {
        let fixture = try makeFixture()
        let manager = fixture.controller.workspaceManager
        addTile(WindowToken(pid: 976_021, windowId: 976_121), to: fixture)
        let token = WindowToken(pid: 976_021, windowId: 976_122)

        try liveCreate(token, in: fixture)

        XCTAssertEqual(manager.entry(for: token)?.mode, .floating)
        XCTAssertNil(manager.scratchpadIndex(for: token))
        XCTAssertNil(manager.hiddenState(for: token))
    }

    func testDialogsChildWindowsAndTiledWindowsStayOutOfTheSlot() throws {
        for kind in [WindowKind.dialog, .modal, .child, .tile] {
            let fixture = try makeFixture()
            let token = WindowToken(pid: 976_031, windowId: 976_131)

            try liveCreate(token, in: fixture, kind: kind)

            XCTAssertNil(fixture.controller.workspaceManager.scratchpadIndex(for: token), "\(kind)")
        }
    }

    func testAnAppRuleSlotWinsOverTheCollectingSlot() throws {
        let fixture = try makeFixture(rules: [AppRule(bundleId: Self.bundleId, scratchpad: 2)])
        let token = WindowToken(pid: 976_041, windowId: 976_141)

        try liveCreate(token, in: fixture)

        XCTAssertEqual(fixture.controller.workspaceManager.scratchpadIndex(for: token), 2)
    }

    func testACollectedWindowLeavesTheSlotWhenItsAppGetsATile() throws {
        let fixture = try makeFixture()
        let manager = fixture.controller.workspaceManager
        let token = WindowToken(pid: 976_051, windowId: 976_151)
        try liveCreate(token, in: fixture)
        fixture.controller.releaseCollectedWindowsOfTiledApps()
        XCTAssertEqual(manager.scratchpadIndex(for: token), 1)

        addTile(WindowToken(pid: token.pid, windowId: 976_152), to: fixture)
        fixture.controller.releaseCollectedWindowsOfTiledApps()

        XCTAssertNil(manager.scratchpadIndex(for: token))
        XCTAssertEqual(manager.entry(for: token)?.mode, .floating)
        XCTAssertNil(manager.manualLayoutOverride(for: token))
        XCTAssertTrue(fixture.controller.collectedScratchpadTokens.isEmpty)
    }

    func testAWindowInTheSlotByAppRuleStaysInTheSlotWhenItsAppGetsATile() throws {
        let fixture = try makeFixture(rules: [AppRule(bundleId: Self.bundleId, scratchpad: 1)])
        let token = WindowToken(pid: 976_061, windowId: 976_161)
        try liveCreate(token, in: fixture)

        addTile(WindowToken(pid: token.pid, windowId: 976_162), to: fixture)
        fixture.controller.releaseCollectedWindowsOfTiledApps()

        XCTAssertEqual(fixture.controller.workspaceManager.scratchpadIndex(for: token), 1)
    }

    func testTheFloatToggleMovesALoneWindowIntoTheSlotAndBackIntoTheLayout() throws {
        let fixture = try makeFixture()
        let manager = fixture.controller.workspaceManager
        let token = WindowToken(pid: 976_071, windowId: 976_171)
        addTile(token, to: fixture)
        manager.setFloatingState(
            FloatingState(
                lastFrame: CGRect(x: 120, y: 80, width: 900, height: 620),
                normalizedOrigin: CGPoint(x: 0.05, y: 0.05),
                referenceMonitorId: fixture.monitor.id,
                restoreToFloating: true
            ),
            for: token
        )

        XCTAssertEqual(fixture.controller.toggleWindowFloating(token), .executed)

        XCTAssertEqual(manager.entry(for: token)?.mode, .floating)
        XCTAssertEqual(manager.scratchpadIndex(for: token), 1)
        XCTAssertEqual(manager.revealedScratchpadIndex(), 1)

        XCTAssertEqual(fixture.controller.toggleWindowFloating(token), .executed)

        XCTAssertEqual(manager.entry(for: token)?.mode, .tiling)
        XCTAssertNil(manager.scratchpadIndex(for: token))
    }

    func testTheFloatToggleKeepsAWindowNextToAnotherTileOfItsApp() throws {
        let fixture = try makeFixture()
        let token = WindowToken(pid: 976_081, windowId: 976_181)
        addTile(token, to: fixture)
        addTile(WindowToken(pid: token.pid, windowId: 976_182), to: fixture)

        XCTAssertEqual(fixture.controller.toggleWindowFloating(token), .executed)

        XCTAssertEqual(fixture.controller.workspaceManager.entry(for: token)?.mode, .floating)
        XCTAssertNil(fixture.controller.workspaceManager.scratchpadIndex(for: token))
    }

    func testTheSlotSettingIsOptionalAndRoundTripsThroughLuau() throws {
        XCTAssertNil(SettingsExport.defaults().scratchpads.floatingWindowsSlot)
        var export = SettingsExport.defaults()
        export.scratchpads.floatingWindowsSlot = 3
        let data = try SettingsLuauDocument.initialSource(export)
        XCTAssertEqual(try SettingsLuauFixture.decode(data).scratchpads.floatingWindowsSlot, 3)

        let settings = try makeFixture(slot: nil).controller.settings
        settings.applyExport(export)
        XCTAssertEqual(settings.scratchpadFloatingWindowsSlot, 3)
        XCTAssertEqual(settings.toExport().scratchpads.floatingWindowsSlot, 3)
    }

    private enum WindowKind {
        case standalone
        case dialog
        case modal
        case child
        case tile
    }

    @MainActor
    private struct Fixture {
        let controller: WMController
        let monitor: Monitor
        let workspaceId: WorkspaceDescriptor.ID
        let focusRecorder: FocusRecorder
        let book: EvaluationBook
    }

    @MainActor
    private final class FocusRecorder {
        var focusedWindowIds: [UInt32] = []
        var frontmostPID: pid_t?
        var frontmostToken: WindowToken?
    }

    @MainActor
    private final class EvaluationBook {
        var facts: [WindowToken: WindowRuleFacts] = [:]
        var decisions: [WindowToken: WindowDecision] = [:]
        var fullscreen: Set<WindowToken> = []
        var withoutAdmissionGeometry: Set<WindowToken> = []

        func windowInfo(_ windowId: UInt32) -> WindowServerInfo? {
            facts.values.lazy.compactMap(\.windowServer).first { $0.id == windowId }
        }
    }

    private func makeFixture(rules: [AppRule] = [], slot: Int? = 1) throws -> Fixture {
        let focusRecorder = FocusRecorder()
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMScratchpadCollectionTests",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    focusRecorder.frontmostPID = pid
                    focusRecorder.focusedWindowIds.append(windowId)
                },
                raiseWindow: { _ in }
            )
        )
        let book = EvaluationBook()
        controller.scheduleScratchpadStackingContinuation = { $0() }
        controller.axEventHandler.frontmostApplicationPIDProvider = { focusRecorder.frontmostPID }
        controller.commandHandler.frontmostFocusedWindowTokenProvider = { focusRecorder.frontmostToken }
        controller.axEventHandler.visibleWindowInfoProvider = { [] }
        controller.axEventHandler.windowInfoProvider = { book.windowInfo($0) }
        controller.axEventHandler.windowInfoBatchProvider = { windowIds in
            Dictionary(uniqueKeysWithValues: windowIds.compactMap { id in book.windowInfo(id).map { (id, $0) } })
        }
        controller.axEventHandler.ruleReevaluation.axWindowRefProvider = { token in
            book.facts[token] == nil ? nil : WindowAdmissionTestSupport.axRef(for: token)
        }
        controller.windowDispositionEvaluationForTests = { [weak controller] token in
            guard let controller, let facts = book.facts[token] else { return nil }
            let appFullscreen = book.fullscreen.contains(token)
            let manualOverride = controller.workspaceManager.manualLayoutOverride(for: token)
            let baseDecision = book.decisions[token]
                ?? controller.windowRuleEngine.decision(for: facts, token: token, appFullscreen: appFullscreen)
            return WMController.WindowDecisionEvaluation(
                token: token,
                facts: facts,
                decision: WindowRuleEngine.applyingManualOverride(baseDecision, manualOverride: manualOverride),
                appFullscreen: appFullscreen,
                manualOverride: manualOverride,
                admissionGeometry: book.withoutAdmissionGeometry
                    .contains(token) ? nil : WindowAdmissionGeometryEvidence(
                        isSizeSettable: true,
                        frame: ScreenCoordinateSpace.toAppKit(rect: facts.windowServer?.frame ?? .zero)
                    )
            )
        }
        controller.windowRuleEngine.rebuild(rules: rules)
        controller.settings.scratchpadFloatingWindowsSlot = slot
        let monitor = Monitor(
            id: .init(displayId: 976_901),
            displayId: 976_901,
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1410),
            hasNotch: false,
            name: "ScratchpadCollection"
        )
        controller.layoutRefreshController.fastFrameProvider = { _, _ in
            CGRect(x: 120, y: 80, width: 900, height: 620)
        }
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        return Fixture(
            controller: controller,
            monitor: monitor,
            workspaceId: workspaceId,
            focusRecorder: focusRecorder,
            book: book
        )
    }

    private func facts(for token: WindowToken, kind: WindowKind) -> WindowRuleFacts {
        WindowRuleFacts(
            appName: "Scratchpad Collection",
            ax: AXWindowFacts(
                role: kAXWindowRole as String,
                subrole: (kind == .dialog ? kAXDialogSubrole : kAXStandardWindowSubrole) as String,
                title: "Calculator",
                hasCloseButton: true,
                hasFullscreenButton: true,
                fullscreenButtonEnabled: kind == .tile,
                hasZoomButton: true,
                hasMinimizeButton: true,
                appPolicy: .regular,
                bundleId: Self.bundleId,
                attributeFetchSucceeded: true,
                isModal: kind == .modal
            ),
            sizeConstraints: .unconstrained,
            windowServer: WindowServerInfo(
                id: UInt32(token.windowId),
                pid: token.pid,
                level: 0,
                frame: Self.windowServerFrame,
                parentId: kind == .child ? 976_999 : 0
            )
        )
    }

    private func liveCreate(
        _ token: WindowToken,
        in fixture: Fixture,
        kind: WindowKind = .standalone,
        countsAsFocused: Bool = false
    ) throws {
        let facts = facts(for: token, kind: kind)
        fixture.book.facts[token] = facts
        let outcome = fixture.controller.axEventHandler.prepareCreateCandidate(
            windowId: UInt32(token.windowId),
            windowInfo: facts.windowServer,
            fallbackToken: token,
            fallbackAXRef: WindowAdmissionTestSupport.axRef(for: token)
        )
        guard case let .prepared(candidate) = outcome else {
            guard kind == .standalone else { return }
            return XCTFail("Expected a prepared create, got \(outcome)")
        }
        fixture.controller.axEventHandler.trackPreparedCreate(candidate, countsAsFocused: countsAsFocused)
        XCTAssertNotNil(fixture.controller.workspaceManager.entry(for: token))
    }

    private func addTile(_ token: WindowToken, to fixture: Fixture) {
        fixture.book.facts[token] = facts(for: token, kind: .tile)
        _ = fixture.controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: token),
            pid: token.pid,
            windowId: token.windowId,
            to: fixture.workspaceId,
            mode: .tiling
        )
    }

    private func completeScratchpadFronting(in fixture: Fixture) throws {
        var awaitingActivation = Set(fixture.controller.workspaceManager.allEntries().map(\.token))
        while let request = fixture.controller.intentLedger.activeManagedRequest {
            guard awaitingActivation.remove(request.token) != nil else {
                return XCTFail("Scratchpad fronting asked for \(request.token) again after its activation")
            }
            let entry = try XCTUnwrap(fixture.controller.workspaceManager.entry(for: request.token))
            fixture.controller.axEventHandler.handleManagedAppActivation(
                entry: entry,
                isWorkspaceActive: true,
                appFullscreen: false,
                source: .workspaceDidActivateApplication,
                activeRequestId: request.requestId
            )
        }
    }
}
