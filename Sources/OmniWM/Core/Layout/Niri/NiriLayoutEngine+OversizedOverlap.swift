// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

extension NiriLayoutEngine {
    func placedWindowFrame(
        _ frame: CGRect,
        of window: NiriWindow,
        in container: NiriContainer,
        frames: NiriLayoutFrames
    ) -> CGRect {
        let anchored = anchoredToTrailingEdge(frame, of: window, in: container, orientation: frames.orientation)
        return overlapWidenedFrame(anchored, of: window, view: frames.renderedMaximizedRect)
    }

    // A window the app will not shrink to its column keeps the column's slot in the strip but widens
    // to its real minimum, overlapping a neighbour instead of pushing the strip. An on-screen slot
    // grows toward the middle of the view and stays inside it; an off-screen one grows away from it.
    func overlapWidenedFrame(_ frame: CGRect, of window: NiriWindow, view: CGRect) -> CGRect {
        guard let minimum = window.overlapMinimumWidth, minimum > frame.width + 0.5 else { return frame }
        let extra = minimum - frame.width
        let isOnScreen = frame.minX >= view.minX - 0.5 && frame.maxX <= view.maxX + 0.5
        let growsRight = (frame.midX < view.midX) == isOnScreen
        var x = growsRight ? frame.minX : frame.minX - extra
        if isOnScreen {
            x = min(max(x, view.minX), max(view.minX, view.maxX - minimum))
        }
        return CGRect(x: x, y: frame.minY, width: minimum, height: frame.height)
    }
}
