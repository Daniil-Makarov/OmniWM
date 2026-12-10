// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import QuartzCore
import XCTest

final class BorderGradientAngleTests: XCTestCase {
    private let pink = SettingsColor(red: 0.9608, green: 0.2627, blue: 0.4078, alpha: 1)
    private let yellow = SettingsColor(red: 0.8784, green: 0.8353, blue: 0.2471, alpha: 0.9333)
    private let cyan = SettingsColor(red: 0.2471, green: 0.7294, blue: 0.8784, alpha: 1)

    private func makeGradient(angle: Double? = 15) -> BorderGradient {
        BorderGradient(
            enabled: true,
            start: pink,
            end: cyan,
            direction: .topLeftToBottomRight,
            dark: BorderGradientColors(start: nil, end: nil, middle: cyan),
            middle: yellow,
            angle: angle
        )
    }

    func testMiddleAndAngleRoundTripThroughLuau() throws {
        var export = SettingsExport.defaults()
        export.borders.gradient = makeGradient()

        let data = try SettingsLuauDocument.initialSource(export)
        let source = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(source.contains("middle"))
        XCTAssertTrue(source.contains("angle"))
        let decoded = try SettingsLuauFixture.decode(data)
        XCTAssertEqual(decoded.borders.gradient, export.borders.gradient)
    }

    func testGradientWithoutMiddleOrAngleOmitsThem() throws {
        var export = SettingsExport.defaults()
        export.borders.gradient = makeGradient(angle: nil)
        export.borders.gradient?.middle = nil
        export.borders.gradient?.dark = nil
        let data = try SettingsLuauDocument.initialSource(export)
        let decoded = try SettingsLuauFixture.decode(data)
        XCTAssertNil(decoded.borders.gradient?.middle)
        XCTAssertNil(decoded.borders.gradient?.angle)
        XCTAssertEqual(decoded.borders.gradient, export.borders.gradient)
    }

    @MainActor
    func testValidationNormalizesAngleAndRejectsNonFinite() {
        let settings = BorderSettings()
        var export = SettingsExport.defaults().borders
        export.gradient = makeGradient(angle: -345)
        settings.apply(export)
        XCTAssertEqual(try XCTUnwrap(settings.gradient?.angle), 15, accuracy: 1e-9)
        XCTAssertEqual(settings.gradient?.middle, yellow)

        let valid = settings.gradient
        export.gradient = makeGradient(angle: .infinity)
        settings.apply(export)
        XCTAssertEqual(settings.gradient, valid)
    }

    @MainActor
    func testResolvedGradientUsesDarkMiddle() {
        let gradient = makeGradient()
        XCTAssertEqual(BorderConfig.resolvedGradient(gradient, isDark: false).middle, yellow)
        XCTAssertEqual(BorderConfig.resolvedGradient(gradient, isDark: true).middle, cyan)
    }

    @MainActor
    func testAngle15UnitPointsMatchHyprland() {
        let points = BorderEffectLayers.angleGradientTopDownPoints(degrees: 15)
        XCTAssertEqual(points.start.x, 0, accuracy: 1e-9)
        XCTAssertEqual(points.start.y, 0, accuracy: 1e-9)
        XCTAssertEqual(points.end.x, 0.4201, accuracy: 1e-3)
        XCTAssertEqual(points.end.y, 1.2032, accuracy: 1e-3)

        let layer = BorderEffectLayers.gradientUnitPoints(for: makeGradient())
        XCTAssertEqual(layer.start.y, 1, accuracy: 1e-9)
        XCTAssertEqual(layer.end.x, 0.4201, accuracy: 1e-3)
        XCTAssertEqual(layer.end.y, -0.2032, accuracy: 1e-3)

        let vertical = BorderEffectLayers.angleGradientTopDownPoints(degrees: 0)
        XCTAssertEqual(vertical.end.x, 0, accuracy: 1e-9)
        XCTAssertEqual(vertical.end.y, 1, accuracy: 1e-9)
        let horizontal = BorderEffectLayers.angleGradientTopDownPoints(degrees: 90)
        XCTAssertEqual(horizontal.end.x, 1, accuracy: 1e-9)
        XCTAssertEqual(horizontal.end.y, 0, accuracy: 1e-9)
    }

    @MainActor
    func testNoAngleKeepsDirectionPoints() {
        let points = BorderEffectLayers.gradientUnitPoints(for: makeGradient(angle: nil))
        XCTAssertEqual(points.start, CGPoint(x: 0, y: 1))
        XCTAssertEqual(points.end, CGPoint(x: 1, y: 0))
    }

    @MainActor
    func testMiddleStopProducesThreeColours() {
        let stops = BorderEffectLayers.gradientStops(for: makeGradient())
        XCTAssertEqual(stops.colors.count, 3)
        XCTAssertEqual(stops.locations, [0, 0.5, 1])
        var plain = makeGradient()
        plain.middle = nil
        XCTAssertEqual(BorderEffectLayers.gradientStops(for: plain).colors.count, 2)
        XCTAssertNil(BorderEffectLayers.gradientStops(for: plain).locations)
    }

    @MainActor
    func testRenderedAngleGradientTopIsPinkAndBottomIsCyan() throws {
        let width = 200
        let height = 100
        let gradient = makeGradient()
        let layer = CAGradientLayer()
        layer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let stops = BorderEffectLayers.gradientStops(for: gradient)
        layer.colors = stops.colors
        layer.locations = stops.locations
        let points = BorderEffectLayers.gradientUnitPoints(for: gradient)
        layer.startPoint = points.start
        layer.endPoint = points.end

        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        layer.render(in: context)
        let image = try XCTUnwrap(context.makeImage())
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        // CGImage rows are stored top row first.
        func pixel(x: Int, row: Int) -> (r: Int, g: Int, b: Int) {
            let offset = row * image.bytesPerRow + x * 4
            return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]))
        }
        let top = pixel(x: width / 2, row: 0)
        let bottom = pixel(x: width / 2, row: height - 1)
        XCTAssertGreaterThan(top.r, top.b, "top \(top)")
        XCTAssertGreaterThan(top.r, top.g, "top \(top)")
        XCTAssertGreaterThan(bottom.b, bottom.r, "bottom \(bottom)")
        XCTAssertGreaterThan(bottom.g, bottom.r, "bottom \(bottom)")
    }
}
