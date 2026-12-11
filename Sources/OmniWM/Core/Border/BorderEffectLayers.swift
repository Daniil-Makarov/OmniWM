// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class BorderEffectLayers {
    let root = CALayer()
    private static let borderColorSpace = CGColorSpaceCreateDeviceRGB()
    let glowColorLayer = CAGradientLayer()
    let glowMaskLayer = CALayer()
    private var glowBandLayers: [CAShapeLayer] = []
    let gradientStrokeLayer = CAGradientLayer()
    let gradientRingMaskLayer = CAShapeLayer()

    init() {
        glowColorLayer.isHidden = true
        glowColorLayer.actions = [
            "colors": NSNull(), "startPoint": NSNull(), "endPoint": NSNull(),
            "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull(),
            "mask": NSNull()
        ]
        glowMaskLayer.actions = [
            "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull()
        ]
        gradientStrokeLayer.isHidden = true
        gradientStrokeLayer.actions = [
            "colors": NSNull(), "startPoint": NSNull(), "endPoint": NSNull(),
            "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull(),
            "mask": NSNull()
        ]
        gradientRingMaskLayer.fillRule = .evenOdd
        gradientRingMaskLayer.strokeColor = nil
        gradientRingMaskLayer.actions = [
            "path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(),
            "position": NSNull(), "contentsScale": NSNull()
        ]
        glowColorLayer.mask = glowMaskLayer
        gradientStrokeLayer.mask = gradientRingMaskLayer
        root.actions = ["bounds": NSNull(), "position": NSNull()]
        root.addSublayer(glowColorLayer)
        root.addSublayer(gradientStrokeLayer)
    }
}

extension BorderEffectLayers {
    func updateEffects(
        geometry: BorderConfig.ResolvedGeometry,
        cornerRadii: WindowCornerRadii,
        config: BorderConfig,
        baseColor: CGColor,
        scale: CGFloat,
        cornerContour: WindowCornerContour? = nil,
        drawsSolidStroke: Bool = false
    ) {
        let gradient = config.gradient.flatMap { $0.enabled ? $0 : nil }
        let surfaceBounds = CGRect(origin: .zero, size: geometry.surfaceFrame.size)
        if gradient != nil || cornerContour != nil || drawsSolidStroke {
            updateStroke(
                gradient, geometry: geometry, cornerRadii: cornerRadii,
                cornerContour: cornerContour, baseColor: baseColor,
                squareCorners: config.squareCorners
            )
        } else {
            gradientStrokeLayer.isHidden = true
        }
        glowColorLayer.frame = surfaceBounds
        glowMaskLayer.frame = surfaceBounds
        if let glow = config.glow, glow.enabled, glow.opacity > 0, geometry.surfacePadding > 0 {
            glowColorLayer.isHidden = false
            if let color = glow.color {
                let color = Self.cgColor(color)
                glowColorLayer.colors = [color, color]
            } else if gradient != nil {
                glowColorLayer.colors = gradientStrokeLayer.colors
            } else {
                glowColorLayer.colors = [baseColor, baseColor]
            }
            glowColorLayer.locations = glow.color == nil && gradient != nil ? gradientStrokeLayer.locations : nil
            let points = glow.color == nil ? gradient.map { Self.gradientUnitPoints(for: $0) } : nil
            glowColorLayer.startPoint = points?.start ?? CGPoint(x: 0, y: 0)
            glowColorLayer.endPoint = points?.end ?? CGPoint(x: 0, y: 1)
            updateGlowBands(
                geometry: geometry,
                cornerRadii: cornerRadii,
                opacity: Self.component(glow.opacity),
                scale: scale,
                cornerContour: cornerContour,
                squareCorners: config.squareCorners
            )
        } else {
            glowColorLayer.isHidden = true
        }
        glowColorLayer.contentsScale = scale
        glowMaskLayer.contentsScale = scale
        gradientStrokeLayer.contentsScale = scale
        gradientRingMaskLayer.contentsScale = scale
    }

    private func updateStroke(
        _ gradient: BorderGradient?,
        geometry: BorderConfig.ResolvedGeometry,
        cornerRadii: WindowCornerRadii,
        cornerContour: WindowCornerContour?,
        baseColor: CGColor,
        squareCorners: Bool
    ) {
        let radii = cornerRadii.normalized(to: geometry.targetFrame.size)
        let ringFrame = geometry.targetFrame.insetBy(dx: -geometry.width, dy: -geometry.width)
        let outerRadii = radii == .zero ? .zero : radii.adding(geometry.width)
        let path = CGMutablePath()
        // Square corners keep the inner edge on the window's own rounded contour, so the
        // ring fills the corner instead of leaving the desktop visible behind it.
        path.addPath(
            squareCorners
                ? Self.roundedRectPath(in: ringFrame, radii: .zero)
                : cornerContour?.path(in: geometry.targetFrame, outset: geometry.width)
                ?? Self.roundedRectPath(in: ringFrame, radii: outerRadii)
        )
        path.addPath(
            cornerContour?.path(in: geometry.targetFrame)
                ?? Self.roundedRectPath(in: geometry.targetFrame, radii: radii)
        )
        let surfaceBounds = CGRect(origin: .zero, size: geometry.surfaceFrame.size)
        let points = gradient.map { Self.gradientUnitPoints(for: $0) }
            ?? Self.gradientUnitPoints(for: BorderGradientDirection.topLeftToBottomRight)
        gradientStrokeLayer.isHidden = false
        gradientStrokeLayer.frame = surfaceBounds
        if let gradient {
            let stops = Self.gradientStops(for: gradient)
            gradientStrokeLayer.colors = stops.colors
            gradientStrokeLayer.locations = stops.locations
        } else {
            gradientStrokeLayer.colors = [baseColor, baseColor]
            gradientStrokeLayer.locations = nil
        }
        gradientStrokeLayer.startPoint = points.start
        gradientStrokeLayer.endPoint = points.end
        gradientRingMaskLayer.frame = surfaceBounds
        gradientRingMaskLayer.path = path
    }

    private func updateGlowBands(
        geometry: BorderConfig.ResolvedGeometry,
        cornerRadii: WindowCornerRadii,
        opacity: CGFloat,
        scale: CGFloat,
        cornerContour: WindowCornerContour?,
        squareCorners: Bool
    ) {
        let padding = geometry.surfacePadding
        let width = geometry.width
        let ringFrame = geometry.targetFrame.insetBy(dx: -width, dy: -width)
        let effectiveScale = max(scale, 1)
        let bandCount = min(48, max(8, Int((padding * effectiveScale).rounded(.up))))
        ensureGlowBandCount(bandCount)
        let bandWidth = padding / CGFloat(bandCount)
        let radii = cornerRadii.normalized(to: geometry.targetFrame.size)
        let bounds = CGRect(origin: .zero, size: geometry.surfaceFrame.size)
        for index in 0 ..< bandCount {
            let innerOffset = CGFloat(index) * bandWidth
            let alpha = opacity * (1 - (innerOffset + bandWidth) / padding)
            let centerOffset = innerOffset + bandWidth / 2
            let band = glowBandLayers[index]
            band.isHidden = alpha <= 0.001
            band.frame = bounds
            band.bounds = bounds
            band.contentsScale = effectiveScale
            let bandFrame = ringFrame.insetBy(dx: -centerOffset, dy: -centerOffset)
            band.path = squareCorners
                ? Self.roundedRectPath(in: bandFrame, radii: .zero)
                : cornerContour?.path(in: geometry.targetFrame, outset: width + centerOffset)
                ?? Self.roundedRectPath(in: bandFrame, radii: radii.adding(width + centerOffset))
            band.lineWidth = bandWidth
            band.strokeColor = CGColor(gray: 1, alpha: alpha)
        }
    }

    private func ensureGlowBandCount(_ count: Int) {
        while glowBandLayers.count < count {
            let band = CAShapeLayer()
            band.fillColor = nil
            band.actions = [
                "path": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(),
                "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull(),
                "hidden": NSNull()
            ]
            glowMaskLayer.addSublayer(band)
            glowBandLayers.append(band)
        }
        while glowBandLayers.count > count {
            glowBandLayers.removeLast().removeFromSuperlayer()
        }
    }

    private static func roundedRectPath(in rect: CGRect, radii: WindowCornerRadii) -> CGPath {
        let path = CGMutablePath()
        guard rect.width > 0, rect.height > 0, !rect.isInfinite, !rect.isNull else { return path }
        let radii = radii.normalized(to: rect.size)

        path.move(to: CGPoint(x: rect.minX + radii.bottomLeft, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - radii.bottomRight, y: rect.minY))
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
            tangent2End: CGPoint(x: rect.maxX, y: rect.minY + radii.bottomRight),
            radius: radii.bottomRight
        )

        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radii.topRight))
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.maxX - radii.topRight, y: rect.maxY),
            radius: radii.topRight
        )

        path.addLine(to: CGPoint(x: rect.minX + radii.topLeft, y: rect.maxY))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX, y: rect.maxY - radii.topLeft),
            radius: radii.topLeft
        )

        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radii.bottomLeft))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.minY),
            tangent2End: CGPoint(x: rect.minX + radii.bottomLeft, y: rect.minY),
            radius: radii.bottomLeft
        )
        path.closeSubpath()
        return path
    }
}

extension BorderEffectLayers {
    static func gradientStops(for gradient: BorderGradient) -> (colors: [CGColor], locations: [NSNumber]?) {
        if let middle = gradient.middle {
            return (
                colors: [cgColor(gradient.start), cgColor(middle), cgColor(gradient.end)],
                locations: [0, 0.5, 1]
            )
        }
        return (colors: [cgColor(gradient.start), cgColor(gradient.end)], locations: nil)
    }

    static func gradientUnitPoints(for gradient: BorderGradient) -> (start: CGPoint, end: CGPoint) {
        guard let angle = gradient.angle, angle.isFinite else {
            return gradientUnitPoints(for: gradient.direction)
        }
        let topDown = angleGradientTopDownPoints(degrees: angle)
        // CALayer unit space is y-up (see topLeftToBottomRight: top-left = (0, 1)).
        return (
            start: CGPoint(x: topDown.start.x, y: 1 - topDown.start.y),
            end: CGPoint(x: topDown.end.x, y: 1 - topDown.end.y)
        )
    }

    /// Hyprland-style angle gradient in normalized top-down coordinates (x right, y down).
    /// For a in [0, 90]: s = sin(a), progress t = s·x + (1−s)·y, so 0° = top→bottom, 90° = left→right.
    /// Other quadrants are mirrored the way Hyprland does it.
    static func angleGradientTopDownPoints(degrees: Double) -> (start: CGPoint, end: CGPoint) {
        var a = degrees.truncatingRemainder(dividingBy: 360)
        if a < 0 { a += 360 }
        var flipX = false
        var flipY = false
        if a > 270 {
            flipX = true
            a = 360 - a
        } else if a > 180 {
            flipX = true
            flipY = true
            a -= 180
        } else if a > 90 {
            flipY = true
            a = 180 - a
        }
        let s = sin(a * .pi / 180)
        let dx = s
        let dy = 1 - s
        let lengthSquared = dx * dx + dy * dy
        var start = CGPoint(x: 0, y: 0)
        var end = CGPoint(x: dx / lengthSquared, y: dy / lengthSquared)
        if flipX {
            start.x = 1 - start.x
            end.x = 1 - end.x
        }
        if flipY {
            start.y = 1 - start.y
            end.y = 1 - end.y
        }
        return (start: start, end: end)
    }

    private static func gradientUnitPoints(
        for direction: BorderGradientDirection
    ) -> (start: CGPoint, end: CGPoint) {
        switch direction {
        case .topLeftToBottomRight:
            return (start: CGPoint(x: 0, y: 1), end: CGPoint(x: 1, y: 0))
        case .topRightToBottomLeft:
            return (start: CGPoint(x: 1, y: 1), end: CGPoint(x: 0, y: 0))
        }
    }

    static func cgColor(_ color: SettingsColor) -> CGColor {
        CGColor(
            colorSpace: borderColorSpace,
            components: [
                component(color.red),
                component(color.green),
                component(color.blue),
                component(color.alpha)
            ]
        )!
    }

    private static func component(_ value: Double) -> CGFloat {
        guard value.isFinite else { return 0 }
        return CGFloat(min(max(value, 0), 1))
    }
}

extension WindowCornerRadii {
    fileprivate func adding(_ value: CGFloat) -> WindowCornerRadii {
        WindowCornerRadii(
            topLeft: topLeft + value,
            topRight: topRight + value,
            bottomLeft: bottomLeft + value,
            bottomRight: bottomRight + value
        )
    }
}
