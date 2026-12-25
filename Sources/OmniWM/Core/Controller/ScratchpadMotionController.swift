// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

// Animates a scratchpad window as its slot is revealed and hidden. macOS lets no one fade or scale another app's
// window, so a picture of the window makes the move: on a hide the window is parked at once under its picture, on a
// reveal the window takes its place under the picture shortly before the picture stops, and the picture leaves once
// the window is on top. Without the Screen Recording permission the windows appear and disappear at once.
@MainActor
final class ScratchpadMotionController {
    private struct Motion {
        let id: UInt64
        let phase: ScratchpadMotionPhase
        let frame: CGRect
    }

    private static let revealDuration = 0.22
    private static let hideDuration = 0.16
    private static let handoffDuration = 0.08
    // By now the picture is within a point of its final place, so the window can appear under it unnoticed.
    private static let uncoveredRevealDelay = 0.1
    private static let settleInterval = 0.03
    private static let settleAttempts = 20

    private weak var controller: WMController?
    private var motions: [WindowToken: Motion] = [:]
    private var nextId: UInt64 = 1
    private let stage = ScratchpadMotionStage()

    var schedule: (_ seconds: Double, @escaping @MainActor () -> Void) -> Void = { seconds, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { action() }
        }
    }

    var onScreenWindowsFrontToBack: () -> [[String: Any]] = {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
    }

    lazy var play: (ScratchpadMotionPhase, WindowToken, CGRect, Double) -> Bool = { [stage] in
        stage.play($0, token: $1, frame: $2, duration: $3)
    }

    lazy var fadeOut: (WindowToken, Double) -> Void = { [stage] in stage.fadeOut($0, duration: $1) }
    lazy var remove: (WindowToken) -> Void = { [stage] in stage.remove($0) }

    init(controller: WMController?) {
        self.controller = controller
    }

    // Call before the windows are parked.
    func hide(_ entries: [WindowState]) {
        guard let controller, controller.motionPolicy.animationsEnabled else { return }
        let tokens = entries.map(\.token).filter {
            motions[$0]?.phase == .reveal || controller.workspaceManager.hiddenState(for: $0) == nil
        }
        guard !tokens.isEmpty else { return }
        let duration = Self.hideDuration / controller.motionPolicy.animationSpeed
        let windows = layerZeroWindows()
        let memberIds = Set(entries.map(\.windowId))
        for token in tokens where motions[token] != nil {
            begin(.hide, token: token, frame: motions[token]?.frame ?? .zero, duration: duration)
        }
        for (position, window) in windows.enumerated().reversed() {
            guard let token = tokens.first(where: { $0.windowId == window.id }), motions[token] == nil,
                  !windows[..<position].contains(where: {
                      !memberIds.contains($0.id) && $0.frame.intersects(window.frame)
                  })
            else { continue }
            begin(.hide, token: token, frame: window.frame, duration: duration)
        }
    }

    // Returns how long to wait before the window is put at `frame`, nil when nothing is animated. A window that
    // waits under a tile is moved at once: it comes up only after its app is activated.
    func reveal(_ token: WindowToken, at frame: CGRect) -> Double? {
        guard let controller, controller.motionPolicy.animationsEnabled else { return nil }
        let speed = controller.motionPolicy.animationSpeed
        guard begin(.reveal, token: token, frame: frame, duration: Self.revealDuration / speed) else { return nil }
        let windows = layerZeroWindows()
        guard let position = windows.firstIndex(where: { $0.id == token.windowId }),
              windows[..<position].contains(where: { $0.frame.contains(frame) })
        else { return Self.uncoveredRevealDelay / speed }
        return 0
    }

    @discardableResult
    private func begin(
        _ phase: ScratchpadMotionPhase,
        token: WindowToken,
        frame: CGRect,
        duration: Double
    ) -> Bool {
        // A picture that is already up stays where it is only when it is headed for the same place.
        if let motion = motions[token], motion.frame != frame { end(token) }
        guard play(phase, token, frame, duration) else { return false }
        let id = nextId
        nextId &+= 1
        motions[token] = Motion(id: id, phase: phase, frame: frame)
        schedule(duration) { [weak self] in
            guard let self, motions[token]?.id == id else { return }
            if phase == .hide {
                end(token)
            } else {
                handOver(token, id: id, attempts: Self.settleAttempts)
            }
        }
        return true
    }

    private func handOver(_ token: WindowToken, id: UInt64, attempts: Int) {
        guard let motion = motions[token], motion.id == id else { return }
        guard attempts == 0 || isOnTop(token, at: motion.frame) else {
            schedule(Self.settleInterval) { [weak self] in
                self?.handOver(token, id: id, attempts: attempts - 1)
            }
            return
        }
        fadeOut(token, Self.handoffDuration)
        schedule(Self.handoffDuration) { [weak self] in
            guard let self, motions[token]?.id == id else { return }
            end(token)
        }
    }

    private func end(_ token: WindowToken) {
        motions[token] = nil
        remove(token)
    }

    private func isOnTop(_ token: WindowToken, at frame: CGRect) -> Bool {
        let manager = controller?.workspaceManager
        let memberIds = Set(manager?.scratchpadIndex(for: token)
            .map { manager?.scratchpadMembers(in: $0) ?? [] }?.map(\.windowId) ?? [])
        for window in layerZeroWindows() where window.frame.intersects(frame) {
            if window.id == token.windowId { return true }
            if !memberIds.contains(window.id) { return false }
        }
        return false
    }

    private func layerZeroWindows() -> [(id: Int, frame: CGRect)] {
        onScreenWindowsFrontToBack().compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let id = window[kCGWindowNumber as String] as? UInt32,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return (Int(id), ScreenCoordinateSpace.toAppKit(rect: frame))
        }
    }
}
