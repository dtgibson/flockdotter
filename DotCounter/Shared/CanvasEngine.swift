import SwiftUI
import DotCounterCore
import QuartzCore

@MainActor final class CanvasEngine {
    private static let cacheThreshold = 2_000
    @Observable final class DrawingStatus { var visible = false }
    let status = DrawingStatus()
    var workspace: Workspace
    var appearance: MarkerAppearance
    var connections: ConnectionPresentation
    var viewport = ViewportTransform(imageSize: CGSize(width: 1, height: 1), canvasSize: .zero)
    var imageID: UUID?
    var publicationEpoch: UUID?
    private var gestureVisibilityGeneration: UInt64?
    var gestureEpoch: UUID?
    var lastFit = -1, lastZoom = 0
    var lastSelection: UUID?
    var start: CGPoint?, previous: CGPoint?, movingID: UUID?, preview: CGPoint?
    var dragged = false, navigation = false
    var invalidate: (() -> Void)?
    private var markerOverlay: CanvasOverlay?
    private var preparedOverlay: (image: CanvasOverlay, markers: [Marker])?
    private var active: (key: OverlayKey, control: NearestNeighborCancellation)?
    private var failedKey: OverlayKey?
    private var drawingTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private(set) var waitingForMarkers = false
    private var backingScale: CGFloat = 1
    #if DEBUG
    var qaDidDraw: ((Double) -> Void)?
    var qaDisableMarkerCache = false
    var qaDrawingTask: Task<Void, Never>? { drawingTask }
    #endif
    init(_ workspace: Workspace) {
        self.workspace = workspace
        appearance = workspace.appearance
        connections = workspace.connections
        #if DEBUG
        if NativeQARecorder.shared.enabled, ProcessInfo.processInfo.environment["DOTCOUNTER_QA_CONTINUOUS_NAV"] == "1" {
            NativeQARecorder.shared.navigationDriver = { [weak self] seconds in
                guard let self else { return }
                self.pan(CGSize(width: sin(seconds * 3) * 1.5, height: cos(seconds * 2) * 0.8))
                self.zoom(exp(sin(seconds * 2) * 0.0008), at: CGPoint(x: self.viewport.canvasSize.width / 2, y: self.viewport.canvasSize.height / 2))
            }
        }
        #endif
    }
    deinit {
        active?.control.cancel()
        progressTask?.cancel()
    }
    func update(size: CGSize, workingRect: CGRect? = nil) {
        workspace.prepareRenumberDrawing = { [weak self] markers, snapshot, control in
            guard let self, self.workspace.dotVisibility != .hidden, markers.count >= Self.cacheThreshold,
                  let key = self.overlayKey(snapshot: snapshot) else { return }
            self.preparedOverlay = nil
            let result = try await CanvasOverlay.prepare(key: key, markers: markers, control: control)
            try control.checkCancellation()
            if let result, self.overlayKey(snapshot: snapshot) == key {
                self.preparedOverlay = (result, markers)
            }
        }
        if workspace.dotVisibility == .hidden || workspace.total < Self.cacheThreshold || publicationEpoch != workspace.lifecycleEpoch {
            retireRequest()
        }
        let geometryChanged = size != viewport.canvasSize || (workingRect != nil && workingRect != viewport.workingRect)
        if geometryChanged { cancel() }
        cancelObsoleteGesture()
        if publicationEpoch != workspace.lifecycleEpoch { cancel(); publicationEpoch = workspace.lifecycleEpoch }
        if imageID != workspace.snapshot?.workspaceID {
            imageID = workspace.snapshot?.workspaceID
            markerOverlay = nil; preparedOverlay = nil
            let identity = workspace.candidate?.identity
            viewport = ViewportTransform(imageSize: CGSize(width: identity?.pixelWidth ?? 1, height: identity?.pixelHeight ?? 1), canvasSize: size)
            cancel()
        }
        viewport.resize(to: size, workingRect: workingRect)
        if lastFit != workspace.fitCommand { viewport.fit(); lastFit = workspace.fitCommand }
        if lastZoom != workspace.zoomCommand { viewport.zoom(by: pow(1.4, CGFloat(workspace.zoomCommand - lastZoom)), around: CGPoint(x: size.width/2, y: size.height/2)); lastZoom = workspace.zoomCommand; if viewport.zoomFactor > 1.5 { workspace.requestDetail() } }
        if let selected = workspace.selectedID, selected != lastSelection || geometryChanged,
           workspace.dotVisibility != .hidden,
           let marker = workspace.markers.first(where: { $0.id == selected }) {
            viewport.reveal(x: marker.x, y: marker.y)
        }
        lastSelection = workspace.selectedID
    }
    func draw(_ context: CGContext, size: CGSize) {
        var complete = true
        defer { waitingForMarkers = !complete }
        #if DEBUG
        let qaStarted = CACurrentMediaTime()
        defer {
            if complete {
                qaDidDraw?(CACurrentMediaTime() - qaStarted)
                if let snapshot = workspace.snapshot, let identity = workspace.candidate?.identity {
                    NativeQARecorder.shared.drewCanvas(revision: snapshot.revision, total: workspace.total, image: [identity.pixelWidth, identity.pixelHeight], started: qaStarted)
                }
            }
        }
        #endif
        context.setFillColor(CGColor(red: 0.859, green: 0.89, blue: 0.898, alpha: 1)); context.fill(CGRect(origin: .zero, size: size))
        guard let candidate = workspace.candidate else { retireRequest(); return }
        let rect = viewport.imageRect
        context.saveGState(); context.clip(to: rect.intersection(CGRect(origin: .zero, size: size)))
        defer { context.restoreGState() }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(candidate.preview, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()

        let visibility = workspace.dotVisibility
        guard visibility != .hidden else { retireRequest(); return }
        cancelObsoleteGesture()
        let appearance = self.appearance
        let center: (Marker) -> CGPoint = { marker in
            let normalized = marker.id == self.movingID ? self.preview : nil
            return self.viewport.screenPoint(x: Double(normalized?.x ?? CGFloat(marker.x)), y: Double(normalized?.y ?? CGFloat(marker.y)))
        }
        backingScale = max(1, hypot(context.ctm.a, context.ctm.b))
        #if DEBUG
        let cacheAllowed = !qaDisableMarkerCache
        #else
        let cacheAllowed = true
        #endif
        if cacheAllowed, workspace.total >= Self.cacheThreshold, let snapshot = workspace.snapshot,
           let key = overlayKey(snapshot: snapshot), failedKey != key {
            if let prepared = preparedOverlay, prepared.image.key.revision <= key.revision {
                // A canceled renumber and a later edit can share a revision.
                if prepared.image.key == key, prepared.markers == workspace.markers {
                    markerOverlay = prepared.image
                }
                preparedOverlay = nil
            }
            guard let overlay = markerOverlay, overlay.key == key else {
                complete = false
                requestOverlay(key)
                return
            }
            retireRequest()
            overlay.draw(context, at: rect.origin, connections: connections.isVisible, opacity: visibility.opacity)
        } else {
            retireRequest()
            // Use the same isolated annotation composition as the cached path.
            // Overlap, anti-aliased edges and opacity then agree at every zoom.
            let needsGroup = visibility == .faded || workspace.total >= Self.cacheThreshold
            if needsGroup {
                context.setAlpha(visibility.opacity)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            defer { if needsGroup { context.endTransparencyLayer() } }
            ConnectionRenderer.draw(context: context, markers: workspace.markers, bounds: rect,
                                    presentation: connections, center: center)
            for (index, marker) in workspace.markers.enumerated() {
                MarkerRenderer.draw(context: context, label: index + 1, center: center(marker), bounds: rect,
                                    fontSize: 12, selected: marker.id == workspace.selectedID, appearance: appearance)
            }
        }
    }
    private func overlayKey(snapshot: RecoverySnapshot) -> OverlayKey? {
        let photo = viewport.imageRect
        let previous = active?.key ?? markerOverlay?.key
        let reuse = previous?.size == photo.size && previous?.backing == backingScale ? previous?.pixels : nil
        guard let pixels = OverlayKey.crop(photo: photo, canvas: viewport.canvasSize, backing: backingScale,
            previous: reuse, paired: snapshot.markers.count <= MarkerRenderer.layoutCapacity) else { return nil }
        return OverlayKey(epoch: workspace.lifecycleEpoch, workspace: snapshot.workspaceID, revision: snapshot.revision,
            size: photo.size, backing: backingScale, appearance: appearance, selection: workspace.selectedID,
            moving: movingID, preview: preview, pixels: pixels.marks, linePixels: pixels.lines,
            singleConnections: pixels.marks.width * pixels.marks.height > OverlayKey.layerPixelLimit ? connections.isVisible : nil)
    }

    private func retireRequest() {
        active?.control.cancel()
        active = nil
        progressTask?.cancel()
        progressTask = nil
        if status.visible {
            Task { [weak self] in
                guard let self, self.active == nil else { return }
                self.status.visible = false
            }
        }
    }

    private func requestOverlay(_ key: OverlayKey) {
        if let active {
            if active.key != key { active.control.cancel() }
            // Drain before admitting the newest geometry. Intermediate gesture
            // frames never queue their own bitmap or marker array.
            return
        }
        if drawingTask != nil { return }
        let control = NearestNeighborCancellation(), markers = workspace.markers
        active = (key, control)
        failedKey = nil
        if progressTask == nil {
            progressTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                guard let self, self.active != nil else { return }
                self.status.visible = true
            }
        }
        let reuse = markerOverlay.flatMap { !$0.paired && $0.key.matchesMarks(of: key) ? $0.marks : nil }
        drawingTask = Task { [weak self] in
            let result = try? await CanvasOverlay.prepare(key: key, markers: markers, reusing: reuse, control: control)
            guard let self else { return }
            self.drawingTask = nil
            defer { self.active = nil; self.invalidate?() }
            do { try control.checkCancellation() } catch { return }
            guard self.active?.control === control, self.workspace.dotVisibility != .hidden, let snapshot = self.workspace.snapshot,
                  self.overlayKey(snapshot: snapshot) == key else { return }
            if let result { self.markerOverlay = result }
            else { self.failedKey = key } // Direct, complete fallback on allocation failure.
        }
    }

    #if DEBUG
    nonisolated static func qaPrepareSurfaces(markers: [Marker], size: CGSize,
                                             control: NearestNeighborCancellation) async throws {
        let key = OverlayKey(epoch: UUID(), workspace: UUID(), revision: 0, size: size, backing: 2,
            appearance: .defaultAppearance, selection: nil, moving: nil, preview: nil,
            pixels: CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2),
            linePixels: CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2))
        _ = try await CanvasOverlay.prepare(key: key, markers: markers, control: control)
    }
    #endif
    func begin(_ point: CGPoint, radius: CGFloat, forcePan: Bool = false) {
        guard !workspace.busy, !workspace.clearing, workspace.candidate != nil else { return }
        cancel()
        gestureEpoch = workspace.lifecycleEpoch
        gestureVisibilityGeneration = workspace.visibilityGeneration
        start = point; previous = point
        navigation = forcePan || waitingForMarkers || !workspace.canEditCount
        if !navigation, workspace.mode == .edit { movingID = viewport.nearestMarker(at: point, markers: workspace.markers, radius: radius); if let movingID { workspace.selectedID = movingID } }
    }
    func drag(_ point: CGPoint, threshold: CGFloat) {
        cancelObsoleteGesture()
        guard let gestureEpoch, workspace.isLive(gestureEpoch), let start, let previous else { return }
        if hypot(point.x - start.x, point.y - start.y) >= threshold { dragged = true }
        guard dragged else { return }
        if let movingID, !navigation {
            _ = movingID; preview = viewport.normalizedPoint(at: point)
        } else { viewport.pan(by: CGPoint(x: point.x - previous.x, y: point.y - previous.y)) }
        self.previous = point; invalidate?()
    }
    func end(_ point: CGPoint, radius: CGFloat) {
        defer { cancel(); invalidate?() }
        cancelObsoleteGesture()
        guard let gestureEpoch, workspace.isLive(gestureEpoch), start != nil else { return }
        if dragged {
            if let movingID, let location = viewport.normalizedPoint(at: point), !navigation { workspace.move(movingID, to: location) }
        } else if !navigation, let location = viewport.normalizedPoint(at: point) {
            workspace.tap(location, hit: viewport.nearestMarker(at: point, markers: workspace.markers, radius: radius))
        }
    }
    private func cancelObsoleteGesture() {
        if let gestureVisibilityGeneration, gestureVisibilityGeneration != workspace.visibilityGeneration { cancel() }
    }
    func cancel() { gestureVisibilityGeneration = nil; gestureEpoch = nil; start = nil; previous = nil; movingID = nil; preview = nil; dragged = false; navigation = false }
    func zoom(_ factor: CGFloat, at point: CGPoint) { guard !workspace.clearing else { return }; cancel(); viewport.zoom(by: factor, around: point); if viewport.zoomFactor > 1.5 { workspace.requestDetail() }; invalidate?() }
    func pan(_ delta: CGSize) { guard !workspace.clearing else { return }; cancel(); viewport.pan(by: CGPoint(x: delta.width, y: delta.height)); invalidate?() }
}
