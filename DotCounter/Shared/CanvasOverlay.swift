import CoreGraphics
import Foundation
import DotCounterCore

/// Pixel coordinates relative to the upper-left corner of the photo. The
/// clip follows the viewport on large zooms. A small margin absorbs short
/// pans without allocating a bitmap the size of the zoomed photograph.
struct OverlayKey: Equatable, Sendable {
    let epoch: UUID
    let workspace: UUID
    let revision: UInt64
    let size: CGSize
    let backing: CGFloat
    let appearance: MarkerAppearance
    let selection: UUID?
    let moving: UUID?
    let preview: CGPoint?
    let pixels: CGRect
    var linePixels: CGRect
    // A single fully composited frame fits the same 64 MB budget on large
    // Retina windows. Changing the requested line state invalidates it.
    var singleConnections: Bool? = nil

    static let layerPixelLimit: CGFloat = 8_000_000

    static func crop(photo: CGRect, canvas: CGSize, backing: CGFloat, previous: CGRect?, paired: Bool) -> (marks: CGRect, lines: CGRect)? {
        let scale = CGAffineTransform(scaleX: backing, y: backing)
        let bounds = CGRect(origin: .zero, size: photo.size).applying(scale).integral
        let visible = CGRect(origin: CGPoint(x: -photo.minX, y: -photo.minY), size: canvas)
            .applying(scale).integral.intersection(bounds)
        guard !visible.isEmpty else { return nil }
        // Keep the path on one exact clip. Splitting a long diagonal or
        // enlarging its clip changes Core Graphics antialias coverage.
        func fits(_ rect: CGRect, layers: Int = 2) -> Bool {
            rect.width <= 16_384 && rect.height <= 16_384
                && rect.width * rect.height * CGFloat(layers) <= 2 * layerPixelLimit
        }
        guard fits(visible, layers: 1) else { return nil }
        guard fits(visible) else { return (visible, visible) }
        if let previous, fits(previous), previous.contains(visible), bounds.contains(previous) {
            return (previous, paired ? previous : visible)
        }
        let padded = visible.insetBy(dx: -64, dy: -64).intersection(bounds)
        return (!paired && fits(padded) ? padded : visible, visible)
    }

    func matchesMarks(of other: OverlayKey) -> Bool {
        var comparison = self
        comparison.linePixels = other.linePixels
        return comparison == other
    }

    func center(_ marker: Marker) -> CGPoint {
        let point = marker.id == moving ? preview : nil
        return CGPoint(x: (point?.x ?? CGFloat(marker.x)) * size.width, y: (point?.y ?? CGFloat(marker.y)) * size.height)
    }
}

/// One foreground in painter order and one complete open path behind it.
/// The pair is never made visible piecemeal. Each job owns its CGContext.
struct CanvasOverlay: Sendable {
    let key: OverlayKey
    let marks: [CGImage]
    let lines: CGImage
    let paired: Bool

    func draw(_ context: CGContext, at origin: CGPoint, connections: Bool, opacity: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: 1 / key.backing, y: 1 / key.backing)
        context.translateBy(x: key.pixels.minX, y: key.pixels.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.setAlpha(opacity)
        if key.singleConnections != nil || (connections && paired) {
            context.draw(lines, in: CGRect(origin: .zero, size: key.pixels.size))
            return
        }
        if connections {
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.draw(lines, in: CGRect(x: key.linePixels.minX - key.pixels.minX,
                y: key.pixels.maxY - key.linePixels.maxY, width: key.linePixels.width, height: key.linePixels.height))
        }
        var x: CGFloat = 0
        for image in marks {
            let width = CGFloat(image.width)
            context.draw(image, in: CGRect(x: x, y: 0, width: width, height: key.pixels.height))
            x += width
        }
        if connections { context.endTransparencyLayer() }
    }

    /// One active preparation process-wide, including the renumber path. A
    /// canceled request leaves the queue without allocating its pixel storage.
    private static let queue = DispatchQueue(label: "app.dotcounter.overlays", qos: .userInitiated)
    static func prepare(key: OverlayKey, markers: [Marker], reusing: [CGImage]? = nil, control: NearestNeighborCancellation) async throws -> CanvasOverlay? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try render(key: key, markers: markers, reusing: reusing, control: control) })
            }
        }
    }

    private static func render(key: OverlayKey, markers: [Marker], reusing: [CGImage]?, control: NearestNeighborCancellation) throws -> CanvasOverlay? {
        try control.checkCancellation()
        // Up to four disjoint vertical strips plus a route, 64 MB combined.
        // Narrow strips on small screens would do more clipping than drawing.
        let width = Int(key.pixels.width)
        // Below the 4,096-layout cache limit, rendering complete variants
        // avoids strip setup and an extra group blend on each presentation.
        let paired = key.singleConnections != nil || markers.count <= MarkerRenderer.layoutCapacity
        let strips = reusing != nil || key.singleConnections != nil ? 0 : paired ? 1 : min(4, max(1, width / 256))
        let results = OverlayImages(count: strips + 1)
        let bounds = CGRect(origin: .zero, size: key.size)
        let points = 1 / key.backing
        // At most six digits. Include selection, antialiasing and the full
        // inward-displaced pin, even when its center is outside the viewport.
        let margin: CGFloat = switch key.appearance.style {
        case .plainDots: 14
        case .numberedDots: MarkerRenderer.numberedDotDiameter(label: 100_000) / 2 + 8
        case .numberedPins: MarkerRenderer.minimumBoundsForLabel(maximum: 100_000, fontSize: 12).width + 16
        }
        DispatchQueue.concurrentPerform(iterations: strips + 1) { index in
            let result = autoreleasepool {
                Result { () throws -> CGImage? in
                    try control.checkCancellation()
                    var region = index < strips ? key.pixels : key.linePixels
                    if index < strips {
                        let left = index * width / strips, right = (index + 1) * width / strips
                        region.origin.x += CGFloat(left)
                        region.size.width = CGFloat(right - left)
                    }
                    guard let context = CGContext(data: nil, width: Int(region.width), height: Int(region.height),
                        bitsPerComponent: 8, bytesPerRow: Int(region.width) * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                    context.translateBy(x: -region.minX, y: region.maxY)
                    context.scaleBy(x: key.backing, y: -key.backing)
                    if index == strips, key.singleConnections != false {
                        // Do not filter the route by visible endpoints. An edge
                        // joining two off-screen centers can cross the viewport.
                        try ConnectionRenderer.draw(context: context, markers: markers, bounds: bounds,
                            presentation: .shown, center: key.center, checkCancellation: control.checkCancellation)
                    }
                    if index < strips || paired {
                        let candidates = region.applying(CGAffineTransform(scaleX: points, y: points))
                            .insetBy(dx: -margin, dy: -margin)
                        context.clip(to: bounds)
                        let batch = key.appearance.style == .numberedDots
                            ? MarkerRenderer.NumberedDotBatch(color: key.appearance.color) : nil
                        for i in markers.indices {
                            if i & 127 == 0 { try control.checkCancellation() }
                            let marker = markers[i]
                            let center = key.center(marker)
                            guard candidates.contains(center) else { continue }
                            if let batch {
                                batch.draw(context, label: i + 1, center: center, selected: marker.id == key.selection)
                            } else {
                                MarkerRenderer.draw(context: context, label: i + 1, center: center,
                                    bounds: bounds, selected: marker.id == key.selection, appearance: key.appearance)
                            }
                        }
                    }
                    try control.checkCancellation()
                    return context.makeImage()
                }
            }
            results.set(result, at: index)
        }
        try control.checkCancellation()
        guard var images = try results.complete() else { return nil }
        let lines = images.removeLast()
        return CanvasOverlay(key: key, marks: reusing ?? images, lines: lines, paired: paired)
    }
}

/// Concurrent workers write one immutable result apiece, then drain before
/// the caller inspects any of them, including on failure or cancellation.
private final class OverlayImages: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [Result<CGImage?, Error>?]
    init(count: Int) { slots = Array(repeating: nil, count: count) }
    func set(_ image: Result<CGImage?, Error>, at index: Int) {
        lock.withLock { slots[index] = image }
    }
    func complete() throws -> [CGImage]? {
        try lock.withLock {
            let images = try slots.compactMap { try $0?.get() }
            return images.count == slots.count ? images : nil
        }
    }
}
