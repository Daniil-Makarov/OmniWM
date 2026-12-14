// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class NiriOversizedOverlapTests: XCTestCase {
    private struct Strip {
        let engine: NiriLayoutEngine
        let workspaceId: WorkspaceDescriptor.ID
        let tokens: [WindowToken]
    }

    private let workingFrame = CGRect(x: 0, y: 0, width: 1728, height: 1060)

    private func makeStrip(
        windowCount: Int,
        minimumWidth: CGFloat,
        overlaps: Bool
    ) -> Strip {
        let engine = NiriLayoutEngine(visibleContainerCount: 2)
        engine.policies.overlapsOversizedWindows = overlaps
        let workspaceId = WorkspaceDescriptor.ID()
        let tokens = (1 ... windowCount).map { WindowToken(pid: 717, windowId: $0) }
        for token in tokens {
            _ = engine.addWindow(token: token, to: workspaceId, afterSelection: nil)
        }
        for column in engine.columns(in: workspaceId) {
            column.width = .proportion(0.5)
        }
        for token in tokens {
            engine.updateWindowConstraints(
                for: token,
                constraints: WindowSizeConstraints(
                    minSize: CGSize(width: minimumWidth, height: 1),
                    maxSize: .zero,
                    isFixed: false
                ),
                in: workspaceId,
                motion: .disabled
            )
        }
        return Strip(engine: engine, workspaceId: workspaceId, tokens: tokens)
    }

    private func layout(_ strip: Strip) -> [WindowToken: CGRect] {
        let first = strip.engine.findNode(for: strip.tokens[0], in: strip.workspaceId)
        return strip.engine.calculateLayout(
            state: ViewportState(selectedNodeId: first?.id),
            workspaceId: strip.workspaceId,
            monitorFrame: workingFrame,
            gaps: (0, 0),
            orientation: .horizontal
        )
    }

    func testOversizedWindowsKeepHalfColumnsAndWidenTowardTheMiddle() throws {
        let strip = makeStrip(windowCount: 2, minimumWidth: 1000, overlaps: true)

        let frames = layout(strip)

        XCTAssertEqual(strip.engine.columns(in: strip.workspaceId).map(\.cachedWidth), [864, 864])
        let left = try XCTUnwrap(frames[strip.tokens[0]])
        let right = try XCTUnwrap(frames[strip.tokens[1]])
        XCTAssertEqual(left.minX, 0, accuracy: 0.5)
        XCTAssertEqual(left.width, 1000, accuracy: 0.5)
        XCTAssertEqual(right.maxX, 1728, accuracy: 0.5)
        XCTAssertEqual(right.width, 1000, accuracy: 0.5)
    }

    func testOffScreenOversizedWindowWidensAwayFromTheView() throws {
        let strip = makeStrip(windowCount: 3, minimumWidth: 1000, overlaps: true)

        let frames = layout(strip)

        let offScreen = try XCTUnwrap(frames[strip.tokens[2]])
        XCTAssertGreaterThan(offScreen.minX, 1728 - 136)
        XCTAssertEqual(offScreen.width, 1000, accuracy: 0.5)
    }

    func testWithoutOverlapMinimumWidthStillWidensTheColumn() {
        let strip = makeStrip(windowCount: 2, minimumWidth: 1000, overlaps: false)

        _ = layout(strip)

        XCTAssertEqual(strip.engine.columns(in: strip.workspaceId).map(\.cachedWidth), [1000, 1000])
    }

    func testWindowThatFitsItsColumnIsUnchanged() throws {
        let strip = makeStrip(windowCount: 2, minimumWidth: 400, overlaps: true)

        let frames = layout(strip)

        let left = try XCTUnwrap(frames[strip.tokens[0]])
        XCTAssertEqual(left.width, 864, accuracy: 0.5)
    }
}
