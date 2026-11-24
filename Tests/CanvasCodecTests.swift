import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

@main
enum CanvasCodecTests {
    static func main() {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        precondition(CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess)
        guard let buffer else { fatalError("Missing pixel buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        // Independent color targets verify cropping as well as which end of the image is the top.
        for y in 0..<240 {
            for x in 0..<320 {
                let pixel = bytes + y * CVPixelBufferGetBytesPerRow(buffer) + 4 * x
                let inside = (36..<276).contains(x) && (20..<172).contains(y)
                pixel[0] = inside && x >= 156 ? 220 : 0
                pixel[1] = inside && y >= 96 ? 220 : 0
                pixel[2] = inside && x < 156 ? 220 : 0
                pixel[3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let screen = CGRect(x: -400, y: 80, width: 120, height: 76)
        guard let geom = CanvasCaptureGeometry(screen: screen, content: CGRect(x: 18, y: 10, width: 120, height: 76),
                                               scale: 2, surface: CGSize(width: 320, height: 240)) else {
            fatalError("Invalid Retina fixture")
        }
        let encoder = CanvasEncoder()
        let decoder = CanvasDecoder()
        for revision: UInt64 in [13, 14] {
            let returned = DispatchSemaphore(value: 0)
            var encoded: CanvasVideoFrame?
            encoder.encode(buffer, geometry: geom, revision: revision,
                           at: CMTime(value: Int64(revision), timescale: 30)) { frame in
                encoded = frame
                returned.signal()
            }
            precondition(returned.wait(timeout: .now() + 5) == .success, "Single still frame was buffered")
            guard let packet = encoded?.packet(), let received = CanvasVideoFrame.decode(packet.dropFirst(4)),
                  let image = decoder.image(for: received) else { fatalError("A single H.264 frame must decode") }
            precondition(image.width == 240 && image.height == 152 && received.revision == revision)
            for (x, y) in [(4, 4), (235, 4), (4, 147), (235, 147)] {
                let region = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
                var rgba = [UInt8](repeating: 0, count: 4)
                rgba.withUnsafeMutableBytes { bytes in
                    let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                            bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    context.draw(region, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                precondition((rgba[0] > 120) == (x < 120) && (rgba[1] > 120) == (y >= 76) &&
                             (rgba[2] > 120) == (x >= 120), "Wrong crop/orientation at \(x), \(y): \(rgba)")
            }
        }
        encoder.stop()
        print("Canvas codec passed: standalone H.264 frames, revision, Retina crop and orientation.")
    }
}
