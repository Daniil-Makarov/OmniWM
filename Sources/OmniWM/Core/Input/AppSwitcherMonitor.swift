// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import CoreGraphics
import Foundation

// Recognizes a finished Cmd+Tab: Tab pressed while only Command is held, then Command released.
struct AppSwitcherGesture {
    private var isOpen = false

    mutating func handle(type: CGEventType, keyCode: Int, flags: CGEventFlags) -> Bool {
        switch type {
        case .keyDown:
            if keyCode == kVK_Tab, flags.intersection(WindowSwitcherInput.releaseModifiers) == .maskCommand {
                isOpen = true
            } else if keyCode == kVK_Escape {
                isOpen = false
            }
            return false
        case .flagsChanged:
            guard isOpen, !flags.contains(.maskCommand) else { return false }
            isOpen = false
            return true
        default:
            return false
        }
    }

    mutating func reset() {
        isOpen = false
    }
}

// Listens for the system app switcher, so that an app the user picked there can be told from one that
// activated itself. Listen only: it never changes or delays a key press.
@MainActor
final class AppSwitcherMonitor {
    var onAppPicked: (() -> Void)?

    private var gesture = AppSwitcherGesture()
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let installsTap: Bool

    init(installsTap: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil) {
        self.installsTap = installsTap
    }

    func start() {
        guard installsTap, tap == nil else { return }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            if let userInfo {
                let monitor = Unmanaged<AppSwitcherMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                MainActor.assumeIsolated { monitor.handleTapEvent(type: type, event: event) }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            recordInstallation(false)
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            recordInstallation(false)
            return
        }
        tap = port
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        recordInstallation(true)
    }

    func stop() {
        gesture.reset()
        EventTapTeardown.tearDown(tap: &tap, runLoopSource: &runLoopSource)
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            gesture.reset()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if gesture.handle(type: type, keyCode: keyCode, flags: event.flags) { onAppPicked?() }
    }

    private func recordInstallation(_ installed: Bool) {
        DiagnosticsEventRecorder.shared.recordLifecycle(
            name: installed ? "appSwitcher.tap.installed" : "appSwitcher.tap.failed"
        )
    }
}
