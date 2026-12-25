// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

enum ScratchpadMotionPhase: Equatable {
    case reveal
    case hide
}

// Plays the reveal and the hide of one scratchpad window with a still picture of it. Core Animation runs in the
// render server, so the motion stays smooth while the window's own app is busy with its new frame.
@MainActor
final class ScratchpadMotionWindow: ScratchpadCoverWindow {
    private static let hiddenScale: CGFloat = 0.92
    // Room for the shadow, which the picture draws itself so that it fades and scales along.
    private static let margin: CGFloat = 60

    init() {
        super.init(hasShadow: false)
        picture.shadowColor = .black
        picture.shadowOpacity = 0.35
        picture.shadowRadius = 20
        picture.shadowOffset = CGSize(width: 0, height: -10)
    }

    func present(_ image: CGImage, frame: CGRect, startsHidden: Bool) {
        setFrame(frame.insetBy(dx: -Self.margin, dy: -Self.margin), display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.removeAllAnimations()
        picture.transform = CATransform3DIdentity
        picture.frame = CGRect(origin: CGPoint(x: Self.margin, y: Self.margin), size: frame.size)
        picture.contents = image
        apply(isShown: !startsHidden)
        CATransaction.commit()
        orderFrontRegardless()
    }

    // Starts from what is on screen now, so a quick second press turns the motion around without a jump.
    func play(_ phase: ScratchpadMotionPhase, duration: Double) {
        let current = picture.animationKeys()?.isEmpty == false ? picture.presentation() ?? picture : picture
        let timing = phase == .reveal
            ? CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            : CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = current.opacity
        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: current.transform)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        apply(isShown: phase == .reveal)
        for animation in [opacity, transform] {
            animation.duration = duration
            animation.timingFunction = timing
            picture.add(animation, forKey: animation.keyPath)
        }
        CATransaction.commit()
        CATransaction.flush()
    }

    // The window itself is in place underneath, so only the picture's opacity goes.
    func fadeOut(duration: Double) {
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = picture.presentation()?.opacity ?? picture.opacity
        opacity.duration = duration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.opacity = 0
        picture.add(opacity, forKey: opacity.keyPath)
        CATransaction.commit()
        CATransaction.flush()
    }

    private func apply(isShown: Bool) {
        picture.opacity = isShown ? 1 : 0
        picture.transform = isShown
            ? CATransform3DIdentity
            : CATransform3DMakeScale(Self.hiddenScale, Self.hiddenScale, 1)
    }
}

@MainActor
final class ScratchpadMotionStage {
    private var windows: [WindowToken: ScratchpadMotionWindow] = [:]
    private var idleWindows: [ScratchpadMotionWindow] = []

    isolated deinit {
        for window in Array(windows.values) + idleWindows {
            window.destroy()
        }
    }

    // `frame` is in AppKit coordinates. Returns false when there is no picture to move.
    func play(_ phase: ScratchpadMotionPhase, token: WindowToken, frame: CGRect, duration: Double) -> Bool {
        if let window = windows[token] {
            window.play(phase, duration: duration)
            return true
        }
        guard ScreenCapturePermissionMonitor.shared.isGranted,
              let windowId = UInt32(exactly: token.windowId),
              let image = SkyLight.shared.windowPicture(windowId: windowId)
        else { return false }
        let window = idleWindows.popLast() ?? ScratchpadMotionWindow()
        windows[token] = window
        window.present(image, frame: frame, startsHidden: phase == .reveal)
        window.play(phase, duration: duration)
        return true
    }

    func fadeOut(_ token: WindowToken, duration: Double) {
        windows[token]?.fadeOut(duration: duration)
    }

    func remove(_ token: WindowToken) {
        guard let window = windows.removeValue(forKey: token) else { return }
        window.hide()
        idleWindows.append(window)
    }
}
