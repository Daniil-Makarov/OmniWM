// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

struct ScratchpadCoverTarget: Equatable {
    let windowId: UInt32
    let frame: CGRect

    // Press events often arrive without the window under the pointer, so it is looked up in the window list.
    static func windowId(at quartzPoint: CGPoint, inFrontToBack windows: [[String: Any]]) -> UInt32? {
        for window in windows where window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame.contains(quartzPoint)
            else { continue }
            return window[kCGWindowNumber as String] as? UInt32
        }
        return nil
    }

    // The members a press on the tile would put behind it: those it overlaps from below. A member under another
    // window is left out, the cover would hide that one.
    static func targets(
        tileId: UInt32,
        memberIds: Set<UInt32>,
        inFrontToBack windows: [[String: Any]]
    ) -> [ScratchpadCoverTarget] {
        var others: [CGRect] = []
        var members: [ScratchpadCoverTarget] = []
        for window in windows {
            guard let windowId = window[kCGWindowNumber as String] as? UInt32,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { continue }
            if windowId == tileId {
                return members.filter { $0.frame.intersects(frame) }.reversed()
            }
            guard window[kCGWindowLayer as String] as? Int == 0 else { continue }
            if !memberIds.contains(windowId) {
                others.append(frame)
            } else if !others.contains(where: { $0.intersects(frame) }) {
                members.append(ScratchpadCoverTarget(windowId: windowId, frame: frame))
            }
        }
        return []
    }
}

// A still picture of a scratchpad window, shown over it while macOS has the clicked tile in front.
@MainActor
class ScratchpadCoverWindow: NSPanel {
    private let surfaceId = "scratchpad-cover-\(UUID().uuidString)"
    let picture = CALayer()

    init(hasShadow: Bool = true) {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        level = .floating
        ignoresMouseEvents = true
        self.hasShadow = hasShadow
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .none
        let view = NSView(frame: .zero)
        view.wantsLayer = true
        picture.contentsGravity = .resize
        view.layer?.addSublayer(picture)
        contentView = view
        if windowNumber > 0 {
            SkyLight.shared.excludeFromScreencaptureWindowSelection(UInt32(windowNumber))
        }
        SurfaceCoordinator.shared.register(
            window: self,
            id: surfaceId,
            policy: SurfacePolicy(
                kind: .niriEdgePicture,
                hitTestPolicy: .passthrough,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            )
        )
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    func show(_ image: CGImage, frame: CGRect) {
        setFrame(frame, display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = CGRect(origin: .zero, size: frame.size)
        picture.contents = image
        CATransaction.commit()
        orderFrontRegardless()
        CATransaction.flush()
    }

    func hide() {
        guard isVisible else { return }
        orderOut(nil)
        picture.removeAllAnimations()
        picture.contents = nil
    }

    func destroy() {
        SurfaceCoordinator.shared.unregister(id: surfaceId)
        hide()
        close()
    }
}

@MainActor
final class ScratchpadCover {
    private var windows: [ScratchpadCoverWindow] = []

    isolated deinit {
        for window in windows {
            window.destroy()
        }
    }

    func show(_ targets: [ScratchpadCoverTarget]) -> Bool {
        guard ScreenCapturePermissionMonitor.shared.isGranted else { return false }
        var shown = 0
        for target in targets {
            guard let image = SkyLight.shared.windowPicture(windowId: target.windowId) else { continue }
            if windows.count == shown { windows.append(ScratchpadCoverWindow()) }
            windows[shown].show(image, frame: ScreenCoordinateSpace.toAppKit(rect: target.frame))
            shown += 1
        }
        return shown > 0
    }

    func hide() {
        for window in windows {
            window.hide()
        }
    }
}
