// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceBarWallpaperBackdropTests: XCTestCase {
    private func image(width: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

    func testCapturesEachFrameOnceUntilRefresh() {
        var captures = 0
        let first = image(width: 1)
        let backdrop = WorkspaceBarWallpaperBackdrop { _ in
            captures += 1
            return first
        }
        let frame = CGRect(x: 0, y: 0, width: 600, height: 33)

        XCTAssertTrue(backdrop.image(for: frame) === first)
        XCTAssertTrue(backdrop.image(for: frame) === first)
        XCTAssertEqual(captures, 1)
        XCTAssertNil(backdrop.image(for: .zero))
        XCTAssertEqual(captures, 1)
    }

    func testRefreshReplacesSlicesAndKeepsOldPictureWhenCaptureFails() {
        let first = image(width: 1)
        let second = image(width: 2)
        var next: CGImage? = first
        let backdrop = WorkspaceBarWallpaperBackdrop { _ in next }
        var refreshes = 0
        backdrop.onRefresh = { refreshes += 1 }
        let frame = CGRect(x: 0, y: 0, width: 600, height: 33)
        _ = backdrop.image(for: frame)

        next = second
        backdrop.refresh()
        XCTAssertTrue(backdrop.image(for: frame) === second)

        next = nil
        backdrop.refresh()
        XCTAssertTrue(backdrop.image(for: frame) === second)
        XCTAssertEqual(refreshes, 2)
    }

    func testMissingCaptureIsReportedSoTheBarFallsBackToMaterial() {
        let backdrop = WorkspaceBarWallpaperBackdrop { _ in nil }
        XCTAssertNil(backdrop.image(for: CGRect(x: 0, y: 0, width: 600, height: 33)))
    }
}
