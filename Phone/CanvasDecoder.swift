import CoreGraphics
import Foundation
import VideoToolbox

/// Used on the canvas decode queue. Each frame is an IDR and carries its own parameter sets.
final class CanvasDecoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var sps = Data()
    private var pps = Data()

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    func image(for frame: CanvasVideoFrame) -> CGImage? {
        if session == nil || frame.sps != sps || frame.pps != pps {
            if let session { VTDecompressionSessionInvalidate(session) }
            session = nil
            guard let newFormat = try? CMVideoFormatDescription(h264ParameterSets: [frame.sps, frame.pps]) else { return nil }
            let dimensions = CMVideoFormatDescriptionGetDimensions(newFormat)
            guard dimensions.width == frame.width, dimensions.height == frame.height else { return nil }
            let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: newFormat,
                                               decoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary,
                                               outputCallback: nil, decompressionSessionOut: &session) == noErr else { return nil }
            format = newFormat
            sps = frame.sps
            pps = frame.pps
        }
        guard let session, let format, let block = try? CMBlockBuffer(length: frame.avcc.count) else { return nil }
        let status = frame.avcc.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        }
        guard status == noErr,
              let sample = try? CMSampleBuffer(dataBuffer: block, formatDescription: format, numSamples: 1,
                                               sampleTimings: [], sampleSizes: [frame.avcc.count]) else { return nil }
        // Without the asynchronous or temporal-processing flags, output is delivered before this call returns.
        var image: CGImage?
        let result = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, pixelBuffer, _, _ in
            guard status == noErr, let pixelBuffer else { return }
            VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image)
        }
        guard result == noErr, image?.width == frame.width, image?.height == frame.height else { return nil }
        return image
    }
}
