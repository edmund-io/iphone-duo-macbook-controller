import CoreGraphics

/// The visible window and Pencil hit testing use exactly the same rectangle in Duo points.
struct CanvasViewport {
    private(set) var bounds: CGRect = .zero
    private(set) var imageSize: CGSize = .zero
    private(set) var imageRect: CGRect = .zero
    private var zoom: CGFloat = 1

    mutating func fit(bounds: CGRect, imageSize: CGSize) {
        self.bounds = bounds
        self.imageSize = imageSize
        zoom = 1
        guard imageSize.width > 0, imageSize.height > 0 else { imageRect = .zero; return }
        imageRect = DrawingArea(bounds: bounds, aspectRatio: imageSize.width / imageSize.height).rect
    }

    func normalized(_ point: CGPoint) -> CGPoint? {
        guard bounds.contains(point), imageRect.contains(point), imageRect.width > 0, imageRect.height > 0 else { return nil }
        return CGPoint(x: (point.x - imageRect.minX) / imageRect.width,
                       y: (point.y - imageRect.minY) / imageRect.height)
    }

    /// Keep the image point under the old finger midpoint beneath the new midpoint.
    mutating func navigate(from oldCenter: CGPoint, to newCenter: CGPoint, scale: CGFloat) {
        guard !imageRect.isEmpty, scale.isFinite, scale > 0 else { return }
        let nextZoom = min(8, max(1, zoom * scale))
        let factor = nextZoom / zoom
        let width = imageRect.width * factor
        let height = imageRect.height * factor
        func origin(_ proposed: CGFloat, length: CGFloat, minEdge: CGFloat, maxEdge: CGFloat) -> CGFloat {
            if length <= maxEdge - minEdge { return (minEdge + maxEdge - length) / 2 }
            return min(minEdge, max(maxEdge - length, proposed))
        }
        imageRect = CGRect(x: origin(newCenter.x - (oldCenter.x - imageRect.minX) * factor,
                                     length: width, minEdge: bounds.minX, maxEdge: bounds.maxX),
                           y: origin(newCenter.y - (oldCenter.y - imageRect.minY) * factor,
                                     length: height, minEdge: bounds.minY, maxEdge: bounds.maxY),
                           width: width, height: height)
        zoom = nextZoom
    }
}
