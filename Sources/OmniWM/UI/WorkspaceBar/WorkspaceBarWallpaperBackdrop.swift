// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

// A transparent bar that fills the menu bar left of the notch still has to hide the native app menus
// underneath it. It does that by painting the slice of wallpaper it covers, so it looks like the bar
// sits straight on the desktop, the way the native status items on the right do.
@MainActor
final class WorkspaceBarWallpaperBackdrop {
    static let refreshInterval: TimeInterval = 120

    var capture: (CGRect) -> CGImage?
    var onRefresh: (() -> Void)?
    private var images: [(frame: CGRect, image: CGImage)] = []
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var timer: DispatchSourceTimer?
    private var pendingRefresh: DispatchWorkItem?

    init(capture: @escaping (CGRect) -> CGImage? = { frame in
        guard ScreenCapturePermissionMonitor.shared.isGranted else { return nil }
        return SkyLight.shared.captureWallpaper(in: frame)
    }) {
        self.capture = capture
    }

    // `frame` is in window-server coordinates.
    func image(for frame: CGRect) -> CGImage? {
        guard !frame.isEmpty else { return nil }
        if let cached = images.first(where: { $0.frame == frame }) { return cached.image }
        guard let image = capture(frame) else { return nil }
        if images.count >= 8 { images.removeAll() }
        images.append((frame, image))
        return image
    }

    var isActive: Bool {
        timer != nil
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        if active { start() } else { stop() }
    }

    private func start() {
        let distributed = DistributedNotificationCenter.default() as NotificationCenter
        observers = [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification, 0.5),
            (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification, 0.5),
            (distributed, Notification.Name("AppleInterfaceThemeChangedNotification"), 1.5)
        ].map { center, name, delay in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh(after: delay) }
            })
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + Self.refreshInterval,
            repeating: Self.refreshInterval,
            leeway: .seconds(10)
        )
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.resume()
        self.timer = timer
    }

    private func stop() {
        for observer in observers {
            observer.center.removeObserver(observer.token)
        }
        observers = []
        timer?.cancel()
        timer = nil
        pendingRefresh?.cancel()
        pendingRefresh = nil
        images.removeAll()
    }

    private func scheduleRefresh(after delay: TimeInterval) {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // Recaptures every slice in place, keeping the old picture when a capture fails, so a space switch
    // never flashes the native menus through the bar.
    func refresh() {
        pendingRefresh = nil
        images = images.map { entry in
            (entry.frame, capture(entry.frame) ?? entry.image)
        }
        onRefresh?()
    }
}

extension WorkspaceBarManager {
    func syncWallpaperBackdrop(active: Bool) {
        wallpaperBackdrop.onRefresh = { [weak self] in
            guard let self else { return }
            for instance in barsByMonitor.values {
                instance.applyBackdrop(wallpaperBackdrop)
            }
        }
        wallpaperBackdrop.setActive(active)
    }

    func applyWallpaperBackdrop(
        resolved: ResolvedBarSettings,
        snapshot: WorkspaceBarSnapshot,
        instance: WorkspaceBarInstance
    ) {
        instance.wantsWallpaperBackdrop = snapshot.backgroundStyle == .transparent
            && resolved.notchMode == .fillLeftOfNotch
        instance.applyBackdrop(wallpaperBackdrop)
    }
}

// The panel's content view: the wallpaper slice under the SwiftUI bar.
@MainActor
final class WorkspaceBarBackdropContainerView: NSView {
    private let backdrop = WorkspaceBarBackdropView()

    init(content: NSView) {
        super.init(frame: content.frame)
        wantsLayer = true
        backdrop.frame = bounds
        backdrop.autoresizingMask = [.width, .height]
        backdrop.isHidden = true
        addSubview(backdrop)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    required init?(coder _: NSCoder) {
        nil
    }

    var backdropImage: CGImage? {
        get { backdrop.image }
        set {
            backdrop.image = newValue
            backdrop.isHidden = newValue == nil
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

@MainActor
private final class WorkspaceBarBackdropView: NSView {
    var image: CGImage? {
        didSet {
            guard image !== oldValue else { return }
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        layer?.contentsGravity = .resize
        layer?.contents = image
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}
