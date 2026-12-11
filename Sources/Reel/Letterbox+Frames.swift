import CoreVideo
import CoreGraphics
import ReelCore

/// Frames as macOS hands them over: decoded video (CVPixelBuffer) and pictures of web views (CGImage).
extension Letterbox {
    /// The same for a decoded frame: the brightness plane of the usual video formats (8- and 10-bit), or BGRA.
    /// Nil for formats it doesn't read, as for a dark frame.
    static func frame(of buffer: CVPixelBuffer) -> Frame? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(buffer)
        if CVPixelBufferIsPlanar(buffer) {
            guard videoFormats[format] != nil || fullRangeFormats[format] != nil,
                  let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
            let deep = (videoFormats[format] ?? fullRangeFormats[format]) == 2      // 10-bit: two bytes, the high one last
            // video-range black is 16, full-range 0; a little above either still counts as bar
            return frame(base.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidthOfPlane(buffer, 0),
                         height: CVPixelBufferGetHeightOfPlane(buffer, 0), bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                         step: deep ? 2 : 1, channels: [deep ? 1 : 0], black: videoFormats[format] != nil ? 26 : 12)
        }
        guard format == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return frame(base.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                     bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), step: 4, channels: [0, 1, 2], black: 12)
    }

    /// Formats whose first plane is brightness, with the bytes per sample: video range, then full range.
    private static let videoFormats: [OSType: Int] = [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: 1, kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange: 1,
        kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange: 1, kCVPixelFormatType_420YpCbCr8Planar: 1,
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: 2, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange: 2,
        kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange: 2]
    private static let fullRangeFormats: [OSType: Int] = [
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: 1, kCVPixelFormatType_422YpCbCr8BiPlanarFullRange: 1,
        kCVPixelFormatType_444YpCbCr8BiPlanarFullRange: 1, kCVPixelFormatType_420YpCbCr8PlanarFullRange: 1,
        kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: 2, kCVPixelFormatType_422YpCbCr10BiPlanarFullRange: 2,
        kCVPixelFormatType_444YpCbCr10BiPlanarFullRange: 2]

    /// The same for a picture of a web view (YouTube and WebKit's player, whose frames can't be read directly).
    static func frame(of image: CGImage) -> Frame? {
        let w = image.width, h = image.height
        guard w >= 16, h >= 16, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                     space: CGColorSpaceCreateDeviceRGB(),
                                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return frame(data.assumingMemoryBound(to: UInt8.self), width: w, height: h, bytesPerRow: ctx.bytesPerRow,
                     step: 4, channels: [0, 1, 2], black: 12)
    }
}
