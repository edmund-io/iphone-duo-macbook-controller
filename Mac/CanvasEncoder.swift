import CoreImage
import VideoToolbox

/// ScreenCaptureKit places the window in a fixed-size IOSurface. Convert its
/// top-left content rectangle to pixels before cropping for the encoder.
struct CanvasCaptureGeometry: Equatable {
    let screen: CGRect
    let pixels: CGRect

    init?(screen: CGRect, content: CGRect, scale: CGFloat, surface: CGSize) {
        guard scale.isFinite, scale > 0, Self.valid(screen), Self.valid(content) else { return nil }
        let scaled = content.applying(CGAffineTransform(scaleX: scale, y: scale))
        let bounds = CGRect(origin: .zero, size: surface)
        let crop = scaled.intersection(bounds)
        // Metadata may round an edge by a fraction of a pixel.
        guard Self.valid(crop), abs(crop.width - scaled.width) < 1,
              abs(crop.height - scaled.height) < 1 else { return nil }
        // During an interactive resize the WindowServer can report a new window
        // rectangle before the matching backing surface is ready. Wait until
        // the two aspect ratios agree to within a pixel of rounding per edge.
        let scaleX = crop.width / screen.width
        let scaleY = crop.height / screen.height
        guard abs(scaleX - scaleY) * min(screen.width, screen.height) <= 2 else { return nil }
        self.screen = screen
        self.pixels = crop
    }

    func point(x: Double, y: Double) -> CGPoint? {
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        return CGPoint(x: screen.minX + x * max(0, screen.width - 1),
                       y: screen.minY + y * max(0, screen.height - 1))
    }

    static func valid(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite &&
        rect.width > 0 && rect.height > 0
    }
}

final class CanvasEncoder {
    private let queue = DispatchQueue(label: "io.edmund.iphone-duo-macbook-controller.canvas.encode", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var session: VTCompressionSession?
    private var dimensions = CGSize.zero
    private var stopped = false

    func stop() {
        queue.async {
            self.stopped = true
            self.invalidate()
        }
    }

    deinit { if let session { VTCompressionSessionInvalidate(session) } }

    func encode(_ image: CVPixelBuffer, geometry: CanvasCaptureGeometry, revision: UInt64,
                at time: CMTime, completion: @escaping (CanvasVideoFrame?) -> Void) {
        queue.async {
            guard !self.stopped else { completion(nil); return }
            // Even dimensions for 4:2:0 H.264. Rounding changes less than a source pixel per edge.
            let width = max(2, Int((geometry.pixels.width / 2).rounded()) * 2)
            let height = max(2, Int((geometry.pixels.height / 2).rounded()) * 2)
            let size = CGSize(width: width, height: height)
            if self.dimensions != size { self.configure(width: width, height: height) }
            guard let session = self.session, let pool = VTCompressionSessionGetPixelBufferPool(session) else {
                completion(nil); return
            }
            var destination: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
                  let destination else { completion(nil); return }
            let source = CIImage(cvPixelBuffer: image)
            let topLeft = geometry.pixels
            let crop = CGRect(x: topLeft.minX, y: CGFloat(CVPixelBufferGetHeight(image)) - topLeft.maxY,
                              width: topLeft.width, height: topLeft.height)
            let visible = source.cropped(to: crop)
                .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                .transformed(by: CGAffineTransform(scaleX: size.width / crop.width, y: size.height / crop.height))
            self.context.render(visible, to: destination, bounds: CGRect(origin: .zero, size: size), colorSpace: self.colorSpace)
            let status = VTCompressionSessionEncodeFrame(session, imageBuffer: destination,
                presentationTimeStamp: time, duration: .invalid,
                frameProperties: [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary,
                infoFlagsOut: nil) { status, _, sample in
                    guard status == noErr, let sample else { completion(nil); return }
                    completion(Self.frame(sample, revision: revision, width: width, height: height))
                }
            if status != noErr { completion(nil) }
        }
    }

    private func invalidate() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        dimensions = .zero
    }

    private func configure(width: Int, height: Int) {
        invalidate()
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true]
        var created: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created) == noErr, let created else { return }
        let settings: [CFString: Any] = [kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false, kVTCompressionPropertyKey_MaxKeyFrameInterval: 1,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Baseline_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: 30, kVTCompressionPropertyKey_AverageBitRate: 8_000_000]
        guard VTSessionSetProperties(created, propertyDictionary: settings as CFDictionary) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(created) == noErr else {
            VTCompressionSessionInvalidate(created); return
        }
        session = created
        dimensions = CGSize(width: width, height: height)
    }

    private static func frame(_ sample: CMSampleBuffer, revision: UInt64, width: Int, height: Int) -> CanvasVideoFrame? {
        guard let format = sample.formatDescription, let block = sample.dataBuffer else { return nil }
        func parameter(_ index: Int) -> Data? {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            var length: Int32 = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: &length) == noErr, let pointer, size > 0, length == 4 else { return nil }
            return Data(bytes: pointer, count: size)
        }
        guard let sps = parameter(0), let pps = parameter(1) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard status == noErr else { return nil }
        return CanvasVideoFrame(revision: revision, width: width, height: height, sps: sps, pps: pps, avcc: data)
    }
}
