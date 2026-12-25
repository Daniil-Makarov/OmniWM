// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class AppActivationFocusPolicyTests: XCTestCase {
    func testExternalActivationOnInactiveWorkspaceSwitchesWorkspaceByDefault() async throws {
        let fixture = try await Fixture()
        defer { fixture.stop() }

        await fixture.activateBackgroundApp()

        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.backgroundWorkspaceId)
        XCTAssertEqual(fixture.controller.workspaceManager.selectedManagedToken, fixture.backgroundToken)
    }

    func testExternalActivationOnInactiveWorkspaceKeepsWorkspaceWhenNotFollowing() async throws {
        let fixture = try await Fixture()
        defer { fixture.stop() }
        fixture.controller.settings.focus.followsAppActivation = false

        await fixture.activateBackgroundApp()

        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.visibleWorkspaceId)
        XCTAssertEqual(fixture.controller.workspaceManager.selectedManagedToken, fixture.visibleToken)
        XCTAssertFalse(fixture.focusRequests.values.isEmpty)
        XCTAssertEqual(Set(fixture.focusRequests.values), [fixture.visibleToken])
    }

    func testExternalActivationOfFloatingWindowKeepsWorkspaceWhenNotFollowing() async throws {
        let fixture = try await Fixture(backgroundMode: .floating)
        defer { fixture.stop() }
        fixture.controller.settings.focus.followsAppActivation = false

        await fixture.activateBackgroundApp()

        fixture.assertStayedOnVisibleWorkspace()
    }

    func testFloatingWindowPickedByTheUserSwitchesWorkspaceWhenNotFollowing() async throws {
        let fixture = try await Fixture(backgroundMode: .floating)
        defer { fixture.stop() }
        fixture.controller.settings.focus.followsAppActivation = false
        fixture.controller.axEventHandler.noteUserAppPick()

        await fixture.activateBackgroundApp()

        fixture.assertSwitchedToBackgroundWorkspace()
    }

    func testActivatingAParkedScratchpadWindowOpensItsSlotOnlyWhenTheUserPickedTheApp() async throws {
        for picked in [false, true] {
            let fixture = try await Fixture(backgroundMode: .floating)
            defer { fixture.stop() }
            fixture.controller.settings.focus.followsAppActivation = false
            let manager = fixture.controller.workspaceManager
            manager.setScratchpadMembership(fixture.backgroundToken, to: 1)
            manager.setHiddenState(
                HiddenState(proportionalPosition: .zero, referenceMonitorId: nil, reason: .scratchpad),
                for: fixture.backgroundToken
            )
            manager.setFloatingState(
                FloatingState(
                    lastFrame: CGRect(x: 120, y: 80, width: 300, height: 400),
                    normalizedOrigin: CGPoint(x: 0.1, y: 0.1),
                    referenceMonitorId: nil,
                    restoreToFloating: true
                ),
                for: fixture.backgroundToken
            )
            XCTAssertTrue(fixture.controller.isParkedInScratchpad(fixture.backgroundToken))
            if picked { fixture.controller.axEventHandler.noteUserAppPick() }

            await fixture.activateBackgroundApp()

            XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.visibleWorkspaceId)
            if picked {
                XCTAssertEqual(manager.revealedScratchpadIndex(), 1)
            } else {
                XCTAssertNil(manager.revealedScratchpadIndex())
                fixture.assertStayedOnVisibleWorkspace()
            }
        }
    }

    func testActivationObservedLaterKeepsWorkspaceWhenNotFollowing() async throws {
        for origin in [ActivationCallOrigin.appTerminationProbe, .retry, .probe] {
            let fixture = try await Fixture()
            defer { fixture.stop() }
            fixture.controller.settings.focus.followsAppActivation = false

            await fixture.activateBackgroundApp(source: .focusedWindowChanged, origin: origin)

            fixture.assertStayedOnVisibleWorkspace("\(origin)")
        }
    }

    func testSelfActivationWhileAFloatingWindowIsFocusedKeepsWorkspaceWhenNotFollowing() async throws {
        let fixture = try await Fixture()
        defer { fixture.stop() }
        fixture.controller.settings.focus.followsAppActivation = false
        let floatingToken = fixture.focusFloatingWindowOnVisibleWorkspace()
        fixture.controller.axEventHandler.applicationIsTerminatedProvider = { _ in false }

        await fixture.activateBackgroundApp()
        let verifying = try XCTUnwrap(fixture.controller.intentLedger.openAppTerminationFocusRecovery())
        fixture.controller.deadlineWheel.cancel(intentId: verifying.intent.id)
        fixture.controller.axEventHandler.handleIntentExpired(verifying.intent.id)
        await fixture.settle()

        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.visibleWorkspaceId)
        XCTAssertEqual(fixture.controller.workspaceManager.selectedManagedToken, floatingToken)
        XCTAssertEqual(Set(fixture.focusRequests.values), [floatingToken])
    }

    func testPickedAppThatAnswersLateStillSwitchesWorkspace() async throws {
        let fixture = try await Fixture()
        defer { fixture.stop() }
        fixture.controller.settings.focus.followsAppActivation = false
        fixture.controller.axEventHandler.noteUserAppPick()

        fixture.beginBackgroundAppActivation()
        fixture.controller.axEventHandler.userAppPick.expiresAt = .distantPast
        await fixture.settle()

        fixture.assertSwitchedToBackgroundWorkspace()
        XCTAssertNil(fixture.controller.axEventHandler.userAppPick.activatedPID)
    }

    func testBusyAppThatActivatesItselfLosesFocusBeforeItAnswers() async throws {
        let fixture = try await Fixture()
        defer { fixture.stop() }
        fixture.controller.settings.focus.followsAppActivation = false

        let answer = fixture.beginBusyBackgroundAppActivation()
        await fixture.controller.axEventHandler.userAppPick.busyAppTask?.value

        XCTAssertTrue(fixture.controller.factResolver.isResolvingActivation(of: fixture.backgroundToken.pid))
        fixture.assertStayedOnVisibleWorkspace()
        answer.finish()
        await fixture.controller.factResolver.deferredFactTask?.value
        await fixture.settle()
        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.visibleWorkspaceId)
    }

    func testBusyAppPickedByTheUserKeepsFocusUntilItAnswers() async throws {
        let fixture = try await Fixture()
        defer { fixture.stop() }
        fixture.controller.settings.focus.followsAppActivation = false
        fixture.controller.axEventHandler.noteUserAppPick()

        let answer = fixture.beginBusyBackgroundAppActivation()

        XCTAssertNil(fixture.controller.axEventHandler.userAppPick.busyAppTask)
        XCTAssertTrue(fixture.focusRequests.values.isEmpty)
        answer.finish()
        await fixture.controller.factResolver.deferredFactTask?.value
        await fixture.settle()
        fixture.assertSwitchedToBackgroundWorkspace()
    }

    func testAppSwitcherGestureRecognizesOnlyACompletedCommandTab() {
        var gesture = AppSwitcherGesture()
        func press(_ keyCode: Int, _ flags: CGEventFlags) -> Bool {
            gesture.handle(type: .keyDown, keyCode: keyCode, flags: flags)
        }
        func flagsChanged(_ flags: CGEventFlags) -> Bool {
            gesture.handle(type: .flagsChanged, keyCode: kVK_Command, flags: flags)
        }

        XCTAssertFalse(press(kVK_Tab, .maskCommand))
        XCTAssertFalse(flagsChanged([.maskCommand, .maskShift]))
        XCTAssertTrue(flagsChanged([]))
        XCTAssertFalse(flagsChanged([]))

        XCTAssertFalse(press(kVK_ANSI_C, .maskCommand))
        XCTAssertFalse(flagsChanged([]))

        XCTAssertFalse(press(kVK_Tab, [.maskCommand, .maskControl]))
        XCTAssertFalse(flagsChanged([]))

        XCTAssertFalse(press(kVK_Tab, .maskCommand))
        XCTAssertFalse(press(kVK_Escape, .maskCommand))
        XCTAssertFalse(flagsChanged([]))
    }

    func testExternalActivationRightAfterAClickOutsideManagedWindowsSwitchesWorkspace() async throws {
        let fixture = try await Fixture()
        defer { fixture.stop() }
        fixture.controller.settings.focus.followsAppActivation = false
        fixture.controller.axEventHandler.noteUnmanagedPointerClick()

        await fixture.activateBackgroundApp()

        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.backgroundWorkspaceId)
        XCTAssertEqual(fixture.controller.workspaceManager.selectedManagedToken, fixture.backgroundToken)
    }

    func testFollowsAppActivationDefaultsToTrueWhenMissingAndRoundTrips() throws {
        guard case let .record(focusFields)? = try SettingsLuauFixture.fields()["focus"] else {
            return XCTFail("Expected focus record")
        }
        XCTAssertEqual(focusFields["followsAppActivation"], .boolean(true))

        var values = try SettingsLuauValue.fields(of: .defaults())
        values.set(nil, at: ["focus", "followsAppActivation"][...])
        XCTAssertTrue(try SettingsLuauDocument.decode(values, fields: [:]).focus.followsAppActivation)

        var export = SettingsExport.defaults()
        export.focus.followsAppActivation = false
        let source = try SettingsLuauDocument.initialSource(export)
        XCTAssertFalse(try SettingsLuauFixture.decode(source).focus.followsAppActivation)
    }
}

@MainActor
private struct Fixture {
    let controller: WMController
    let visibleWorkspaceId: WorkspaceDescriptor.ID
    let backgroundWorkspaceId: WorkspaceDescriptor.ID
    let visibleToken = WindowToken(pid: 520_101, windowId: 520_102)
    let backgroundToken = WindowToken(pid: 520_111, windowId: 520_112)
    let focusRequests = FocusRequestRecorder()

    init(backgroundMode: TrackedWindowMode = .tiling) async throws {
        let focusRequests = focusRequests
        controller = WindowAdmissionTestSupport.controller(
            prefix: "OmniWMAppActivationFocusPolicyTests",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    focusRequests.values.append(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                raiseWindow: { _ in }
            )
        )
        let manager = controller.workspaceManager
        visibleWorkspaceId = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        backgroundWorkspaceId = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: true))
        _ = manager.focusWorkspace(id: visibleWorkspaceId)
        _ = WindowAdmissionTestSupport.track(visibleToken, in: visibleWorkspaceId, controller: controller)
        _ = manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: backgroundToken),
            pid: backgroundToken.pid,
            windowId: backgroundToken.windowId,
            to: backgroundWorkspaceId,
            mode: backgroundMode
        )
        XCTAssertTrue(manager.confirmManagedFocus(
            visibleToken,
            in: visibleWorkspaceId,
            activateWorkspaceOnMonitor: false
        ))
        controller.motionPolicy.animationsEnabled = false
        controller.niriLayoutHandler.enableNiriLayout()
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
        controller.layoutRefreshController.layoutState.hasCompletedInitialRefresh = true
        XCTAssertEqual(manager.selectedManagedToken, visibleToken)
        XCTAssertEqual(controller.activeWorkspace()?.id, visibleWorkspaceId)
    }

    func focusFloatingWindowOnVisibleWorkspace() -> WindowToken {
        let manager = controller.workspaceManager
        let token = WindowToken(pid: 520_121, windowId: 520_122)
        _ = manager.addWindow(
            WindowAdmissionTestSupport.axRef(for: token),
            pid: token.pid,
            windowId: token.windowId,
            to: visibleWorkspaceId,
            mode: .floating
        )
        XCTAssertTrue(manager.confirmManagedFocus(token, in: visibleWorkspaceId, activateWorkspaceOnMonitor: false))
        return token
    }

    func activateBackgroundApp(
        source: ActivationEventSource = .workspaceDidActivateApplication,
        origin: ActivationCallOrigin = .external
    ) async {
        beginBackgroundAppActivation(source: source, origin: origin)
        await settle()
    }

    func beginBusyBackgroundAppActivation() -> AsyncStream<Void>.Continuation {
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        let axRef = WindowAdmissionTestSupport.axRef(for: backgroundToken)
        controller.factResolver.deferredFactProvider = { _ in
            for await _ in answers {}
            return FocusedWindowFact(axRef: axRef, isFullscreen: false, isSystemModalSurface: false)
        }
        startServices()
        controller.axEventHandler.handleAppActivation(pid: backgroundToken.pid)
        return answer
    }

    private func startServices() {
        let backgroundPID = backgroundToken.pid
        controller.axEventHandler.frontmostApplicationPIDProvider = { backgroundPID }
        controller.eventIntake.open(sink: controller.eventInterpreter)
        controller.hasStartedServices = true
    }

    func beginBackgroundAppActivation(
        source: ActivationEventSource = .workspaceDidActivateApplication,
        origin: ActivationCallOrigin = .external
    ) {
        let backgroundToken = backgroundToken
        controller.factResolver.factProvider = { pid in
            guard pid == backgroundToken.pid else { return nil }
            return FocusedWindowFact(
                axRef: WindowAdmissionTestSupport.axRef(for: backgroundToken),
                isFullscreen: false,
                isSystemModalSurface: false
            )
        }
        startServices()
        controller.axEventHandler.handleAppActivation(pid: backgroundToken.pid, source: source, origin: origin)
    }

    func settle() async {
        controller.eventIntake.drainNow()
        controller.eventIntake.drainNow()
        await WindowAdmissionTestSupport.drainLayoutRefreshes(controller)
    }

    func assertStayedOnVisibleWorkspace(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(controller.activeWorkspace()?.id, visibleWorkspaceId, message, file: file, line: line)
        XCTAssertEqual(
            controller.workspaceManager.selectedManagedToken, visibleToken, message, file: file, line: line
        )
        XCTAssertEqual(Set(focusRequests.values), [visibleToken], message, file: file, line: line)
    }

    func assertSwitchedToBackgroundWorkspace(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(controller.activeWorkspace()?.id, backgroundWorkspaceId, file: file, line: line)
        XCTAssertEqual(
            controller.workspaceManager.selectedManagedToken, backgroundToken, file: file, line: line
        )
    }

    func stop() {
        controller.hasStartedServices = false
        controller.factResolver.stop()
        controller.eventIntake.close()
        controller.deadlineWheel.stop()
        controller.layoutRefreshController.resetState()
    }
}

@MainActor
private final class FocusRequestRecorder {
    var values: [WindowToken] = []
}
