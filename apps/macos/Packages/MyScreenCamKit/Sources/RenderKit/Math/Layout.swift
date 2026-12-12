import CoreGraphics
import Foundation
import ProjectKit

/// How big the rendered output is.
public enum RenderSizing: Sendable, Equatable {
    /// Scale the natural canvas (source pixels, plus the background frame) by this factor, e.g. 0.5 for 50%.
    case scale(Double)
    /// Fit the natural canvas inside this box (never upscales), e.g. the preview view's backing size.
    case fit(width: Double, height: Double)
}

/// Rounds output dimensions to even pixel counts (video encoders need even sizes for 4:2:0).
public enum EvenPixels {
    /// Nearest even integer ≥ 2.
    public static func round(_ value: Double) -> Int {
        guard value.isFinite else { return 2 }
        return max(2, Int((value / 2).rounded()) * 2)
    }
}

/// Where the recording sits on the output canvas. All rects are in canvas pixels, origin top-left, y down.
public struct CanvasLayout: Sendable, Equatable {
    /// Source (screen) pixel size.
    public let sourceSize: CGSize
    /// Output size; both dimensions even.
    public let canvasSize: CGSize
    /// Where the (zoomed) screen content is drawn. Equal to the whole canvas when the background is off.
    public let contentRect: CGRect
    /// The part of the source shown at 1× zoom (the edit's crop), in source pixels (y down). The whole frame when
    /// there's no crop.
    public let sourceCrop: CGRect

    /// `sourceCrop` nil means the whole source.
    public init(sourceSize: CGSize, canvasSize: CGSize, contentRect: CGRect, sourceCrop: CGRect? = nil) {
        self.sourceSize = sourceSize
        self.canvasSize = canvasSize
        self.contentRect = contentRect
        self.sourceCrop = sourceCrop ?? CGRect(origin: .zero, size: sourceSize)
    }

    /// Canvas pixels per source pixel at 1× zoom.
    public var contentScale: Double { contentRect.width / max(sourceCrop.width, 1) }

    /// `sourceCrop` in normalised source coordinates (the space zooms are evaluated in).
    public var normalizedCrop: NormRect {
        let w = max(sourceSize.width, 1)
        let h = max(sourceSize.height, 1)
        return NormRect(
            x: sourceCrop.minX / w, y: sourceCrop.minY / h, w: sourceCrop.width / w, h: sourceCrop.height / h)
    }

    /// The crop in source pixels (y down), snapped to whole pixels and kept inside the frame; the whole frame for nil.
    public static func sourceCrop(_ crop: NormRect?, sourceSize: CGSize) -> CGRect {
        let full = CGRect(origin: .zero, size: sourceSize)
        guard let crop else { return full }
        let r = crop.denormalized(in: sourceSize)
        let x0 = r.minX.rounded()
        let y0 = r.minY.rounded()
        let snapped = CGRect(
            x: x0, y: y0, width: max(r.maxX.rounded() - x0, 1), height: max(r.maxY.rounded() - y0, 1)
        ).intersection(full)
        return snapped.isNull || snapped.width < 1 || snapped.height < 1 ? full : snapped
    }

    /// A resolution-independent unit for output-space effects (shadows): 1 at a 1080-pixel shorter side.
    public var outputUnit: Double { min(canvasSize.width, canvasSize.height) / 1080 }

    /// Lays out a `sourceSize` recording, of which `crop` (normalised; nil = all of it) is shown. Below, "the
    /// source" means the cropped part.
    ///
    /// - Background off: the canvas is the source scaled by the sizing.
    /// - Background on: the canvas takes the requested aspect ratio around the source (keeping the source's
    ///   pixel density), then `padding × shorter side` is inset and the source is aspect-fitted and centred.
    public static func make(
        sourceSize: CGSize, crop: NormRect? = nil, background: BackgroundSettings, sizing: RenderSizing
    ) -> CanvasLayout {
        let shown = sourceCrop(crop, sourceSize: sourceSize)
        let sw = max(shown.width, 1)
        let sh = max(shown.height, 1)
        var natural = CGSize(width: sw, height: sh)
        if background.enabled, let ratio = background.aspect.ratio {
            if ratio >= sw / sh {
                natural = CGSize(width: sh * ratio, height: sh)
            } else {
                natural = CGSize(width: sw, height: sw / ratio)
            }
        }
        let factor: Double
        switch sizing {
        case .scale(let s):
            factor = s > 0 ? s : 1
        case .fit(let w, let h):
            factor = min(1, min(max(w, 2) / natural.width, max(h, 2) / natural.height))
        }
        let canvas = CGSize(
            width: Double(EvenPixels.round(natural.width * factor)),
            height: Double(EvenPixels.round(natural.height * factor)))

        guard background.enabled else {
            return CanvasLayout(
                sourceSize: sourceSize, canvasSize: canvas, contentRect: CGRect(origin: .zero, size: canvas),
                sourceCrop: shown)
        }
        let padding = min(max(background.padding, 0), 0.45) * min(canvas.width, canvas.height)
        let inner = CGRect(origin: .zero, size: canvas).insetBy(dx: padding, dy: padding)
        let fit = min(inner.width / sw, inner.height / sh)
        let w = (sw * fit).rounded()
        let h = (sh * fit).rounded()
        let content = CGRect(
            x: ((canvas.width - w) / 2).rounded(), y: ((canvas.height - h) / 2).rounded(), width: w, height: h)
        return CanvasLayout(sourceSize: sourceSize, canvasSize: canvas, contentRect: content, sourceCrop: shown)
    }

    /// Content corner radius in canvas pixels for `background.cornerRadius` (a fraction of the shorter side).
    public func contentCornerRadius(_ background: BackgroundSettings) -> Double {
        guard background.enabled else { return 0 }
        return min(max(background.cornerRadius, 0), 0.5) * min(contentRect.width, contentRect.height)
    }
}

/// Webcam overlay geometry.
///
/// The camera image is first shown at its *display* size: its pixel height, with the width set by
/// ``WebcamSettings/sourceAspect`` (the recorded width when that's nil). `aspect` then takes a centred crop of
/// that. Crop rects stay in camera pixels, so drawing a crop into the overlay frame stretches it back to shape.
public enum WebcamLayout {
    /// The camera image's display size: `cameraSize` with its width rescaled to `sourceAspect`.
    public static func displaySize(cameraSize: CGSize, sourceAspect: Double?) -> CGSize {
        guard let ratio = sourceAspect, ratio.isFinite, ratio > 0, cameraSize.height > 0 else { return cameraSize }
        return CGSize(width: cameraSize.height * ratio, height: cameraSize.height)
    }

    /// Width ÷ height of the overlay: the `aspect`'s ratio, or the corrected camera's for `.wide`.
    public static func aspectRatio(for settings: WebcamSettings, cameraSize: CGSize) -> Double {
        if let ratio = settings.aspect.ratio { return ratio }
        let display = displaySize(cameraSize: cameraSize, sourceAspect: settings.sourceAspect)
        return display.width > 0 && display.height > 0 ? display.width / display.height : 16.0 / 9.0
    }

    /// The overlay rect in canvas pixels (y down). `origin` and `width` are fractions of the canvas; the height
    /// follows ``aspectRatio(for:cameraSize:)``. An overlay taller than the canvas (a wide overlay with a tall
    /// aspect) shrinks, keeping its aspect, to the canvas height (see ``maxWidth(for:cameraSize:canvasSize:)``).
    public static func frame(for settings: WebcamSettings, cameraSize: CGSize, canvasSize: CGSize) -> CGRect {
        let ratio = aspectRatio(for: settings, cameraSize: cameraSize)
        var w = max(settings.width, 0) * canvasSize.width
        var h = w / ratio
        if canvasSize.height > 0, h > canvasSize.height {
            h = canvasSize.height
            w = h * ratio
        }
        return CGRect(
            x: settings.origin.x * canvasSize.width, y: settings.origin.y * canvasSize.height, width: w, height: h)
    }

    /// The largest `width` (fraction of the canvas width) whose overlay still fits the canvas height.
    public static func maxWidth(for settings: WebcamSettings, cameraSize: CGSize, canvasSize: CGSize) -> Double {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return 1 }
        return min(1, canvasSize.height * aspectRatio(for: settings, cameraSize: cameraSize) / canvasSize.width)
    }

    /// `origin`, moved as little as possible so the overlay lies inside the canvas.
    public static func clampedOrigin(
        _ origin: NormPoint, for settings: WebcamSettings, cameraSize: CGSize, canvasSize: CGSize
    ) -> NormPoint {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return origin.clamped }
        let size = frame(for: settings, cameraSize: cameraSize, canvasSize: canvasSize).size
        let w = size.width / canvasSize.width
        let h = size.height / canvasSize.height
        return NormPoint(x: min(max(origin.x, 0), max(0, 1 - w)), y: min(max(origin.y, 0), max(0, 1 - h)))
    }

    /// `settings` after `change` (a new size, aspect or camera correction), keeping the overlay's centre: the width
    /// is limited to what fits the canvas height, and the overlay is moved back inside the canvas if needed.
    public static func reshaped(
        _ settings: WebcamSettings, cameraSize: CGSize, canvasSize: CGSize, _ change: (inout WebcamSettings) -> Void
    ) -> WebcamSettings {
        var next = settings
        change(&next)
        guard canvasSize.width > 0, canvasSize.height > 0 else { return next }
        let old = frame(for: settings, cameraSize: cameraSize, canvasSize: canvasSize)
        next.width = min(next.width, maxWidth(for: next, cameraSize: cameraSize, canvasSize: canvasSize))
        let size = frame(for: next, cameraSize: cameraSize, canvasSize: canvasSize).size
        let centred = NormPoint(
            x: (old.midX - size.width / 2) / canvasSize.width, y: (old.midY - size.height / 2) / canvasSize.height)
        next.origin = clampedOrigin(centred, for: next, cameraSize: cameraSize, canvasSize: canvasSize)
        return next
    }

    /// The part of the camera image shown (camera pixels, y down): the largest centred rect with the overlay's
    /// aspect ratio in display space (all of it for `.wide`).
    public static func cropRect(for settings: WebcamSettings, cameraSize: CGSize) -> CGRect {
        let display = displaySize(cameraSize: cameraSize, sourceAspect: settings.sourceAspect)
        guard settings.aspect != .wide, display.width > 0, display.height > 0 else {
            return CGRect(origin: .zero, size: cameraSize)
        }
        let target = aspectRatio(for: settings, cameraSize: cameraSize)
        var w = display.width
        var h = display.height
        if w / h > target { w = h * target } else { h = w / target }
        let pixelsPerUnit = cameraSize.width / display.width
        return CGRect(
            x: (display.width - w) / 2 * pixelsPerUnit, y: (display.height - h) / 2, width: w * pixelsPerUnit,
            height: h)
    }

    /// Corner radius in canvas pixels: `cornerRadius × shorter side` (0.5 = circle or pill).
    public static func cornerRadius(for settings: WebcamSettings, frame: CGRect) -> Double {
        min(max(settings.cornerRadius, 0), 0.5) * min(frame.width, frame.height)
    }

    /// Normalised origin that places an overlay's top-left corner at `canvasPoint` (for dragging on the preview).
    public static func origin(forTopLeft canvasPoint: CGPoint, canvasSize: CGSize) -> NormPoint {
        NormPoint(x: canvasPoint.x / max(canvasSize.width, 1), y: canvasPoint.y / max(canvasSize.height, 1))
    }
}

/// Blur mask geometry.
public enum BlurLayout {
    /// The mask rect in source pixels (y down), clipped to the frame.
    public static func sourceRect(for mask: BlurMask, sourceSize: CGSize) -> CGRect {
        mask.rect.denormalized(in: sourceSize).intersection(CGRect(origin: .zero, size: sourceSize))
    }

    /// Masks active at source time `t` (`start ≤ t ≤ end`).
    public static func active(_ masks: [BlurMask], at t: Double) -> [BlurMask] {
        masks.filter { t >= $0.start && t <= $0.end && $0.rect.w > 0 && $0.rect.h > 0 }
    }
}
