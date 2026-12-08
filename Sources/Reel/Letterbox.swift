import AppKit
import CoreVideo

/// Black bars that are part of a video's picture (a wide film stored in a 16:9 frame, a phone video stored
/// with bars down the sides). Reel's window takes the picture's shape, so bars in the picture would sit in
/// the window for nothing: they're found by looking at frames as they play, and cut.
///
/// Rectangles here are the part of the frame with picture in it, as fractions of the frame (0…1), measured
/// from the top-left corner.
enum Letterbox {
    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    // MARK: One frame

    struct Sides: OptionSet, Equatable {
        let rawValue: Int
        static let top = Sides(rawValue: 1), left = Sides(rawValue: 2), bottom = Sides(rawValue: 4), right = Sides(rawValue: 8)
        static let all: Sides = [.top, .left, .bottom, .right]
    }

    /// What one frame shows: where it's lit, and on which sides that area ends the way a picture does — lit
    /// right across, straight away — rather than the way a dark scene does (a figure on a black stage is lit
    /// somewhere in the middle too, but its outline trails off). Only the first kind of side is the edge of a bar.
    struct Frame: Equatable {
        var box: CGRect
        var edges: Sides
        init(_ box: CGRect, edges: Sides = .all) { self.box = box; self.edges = edges }
    }

    /// Where the picture is in one frame of 8-bit samples: everything but the dark rows and columns around
    /// it. Nil when the frame is dark all over (nothing to tell from it).
    /// `step` is the distance between pixels in bytes and `channels` the bytes of each pixel to look at
    /// (one for brightness alone; three for red, green and blue). A sample above `black` is lit.
    static func frame(_ base: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
                      step: Int, channels: [Int], black: UInt8) -> Frame? {
        guard width >= 16, height >= 16 else { return nil }
        // Not every pixel: about 480 across a row and 270 down a column is plenty to find an edge to the pixel,
        // since a row counts as picture as soon as a few of its samples are lit.
        let dx = max(1, width / 480), dy = max(1, height / 270)
        func lit(_ x: Int, _ y: Int) -> Bool {
            let p = base + y * bytesPerRow + x * step
            for c in channels where p[c] > black { return true }
            return false
        }
        // (a stray bright pixel or two — noise in the bars — doesn't make a row picture)
        func rowLit(_ y: Int) -> Bool {
            var n = 0
            for x in stride(from: 0, to: width, by: dx) where lit(x, y) { n += 1; if n > 3 { return true } }
            return false
        }
        guard let top = (0..<height).first(where: rowLit), let bottom = (top..<height).last(where: rowLit) else { return nil }
        func columnLit(_ x: Int) -> Bool {
            var n = 0
            for y in stride(from: top, through: bottom, by: dy) where lit(x, y) { n += 1; if n > 3 { return true } }
            return false
        }
        guard let left = (0..<width).first(where: columnLit), let right = (left..<width).last(where: columnLit) else { return nil }
        // A picture's edge: two samples in from it (past any blended line), at least half the row or column is lit.
        func rowFull(_ y: Int) -> Bool {
            var n = 0, of = 0
            for x in stride(from: left, through: right, by: dx) { of += 1; if lit(x, y) { n += 1 } }
            return n * 2 >= of
        }
        func columnFull(_ x: Int) -> Bool {
            var n = 0, of = 0
            for y in stride(from: top, through: bottom, by: dy) { of += 1; if lit(x, y) { n += 1 } }
            return n * 2 >= of
        }
        var edges: Sides = []
        if rowFull(min(bottom, top + 2)) { edges.insert(.top) }
        if rowFull(max(top, bottom - 2)) { edges.insert(.bottom) }
        if columnFull(min(right, left + 2)) { edges.insert(.left) }
        if columnFull(max(left, right - 2)) { edges.insert(.right) }
        return Frame(CGRect(x: Double(left) / Double(width), y: Double(top) / Double(height),
                            width: Double(right - left + 1) / Double(width), height: Double(bottom - top + 1) / Double(height)), edges: edges)
    }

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

    // MARK: Placing the picture

    /// The window's shape for a video of shape `source` (width ÷ height) with only `crop` of it shown.
    static func aspect(source: CGFloat, crop: CGRect) -> CGFloat { source * crop.width / crop.height }

    /// Where the whole frame goes so that `crop` of it fills `bounds` (or fits inside, centred, where the
    /// shapes differ: full screen, or beside the playlist). The rest hangs outside and is clipped.
    /// `bounds` has its origin at the bottom-left, as views do.
    static func frame(for crop: CGRect, source: CGFloat, in bounds: CGRect) -> CGRect {
        guard crop != whole, bounds.width > 0, bounds.height > 0, source > 0 else { return bounds }
        let shape = aspect(source: source, crop: crop)
        var shown = bounds
        if bounds.width / bounds.height > shape { shown.size.width = bounds.height * shape } else { shown.size.height = bounds.width / shape }
        shown.origin = CGPoint(x: bounds.midX - shown.width / 2, y: bounds.midY - shown.height / 2)
        let w = shown.width / crop.width, h = shown.height / crop.height
        return CGRect(x: shown.minX - crop.minX * w, y: shown.minY - (1 - crop.maxY) * h, width: w, height: h)
    }

    /// A saved crop that still makes sense (a playlist file could say anything): inside the frame, and not a sliver.
    static func valid(_ crop: CGRect?) -> CGRect? {
        guard let c = crop, c.minX >= 0, c.minY >= 0, c.maxX <= 1.0001, c.maxY <= 1.0001, c.width >= 0.2, c.height >= 0.2,
              c != whole else { return nil }
        return c
    }
}

/// Decides, from the frames of one video as it plays, what to cut.
///
/// Every sampled frame says where it was lit. The crop is the area that was lit over the last while, once
/// that has held still for a moment, cut only on sides where some frame showed a real picture edge: a frame
/// alone proves little (a dark scene looks like bars everywhere), and bars that are really bars stay put.
/// Growing is immediate — picture turning up in what looked like a bar (a subtitle, a scene in a taller
/// shape) is being cut right now — and shrinking waits for the area to settle again, longer each time
/// it has had to grow, so a film whose bars come and go doesn't keep the window moving.
struct LetterboxTracker {
    /// What's cut now: the part of the frame shown. `Letterbox.whole` = nothing cut.
    private(set) var crop: CGRect
    /// Recent frames (dark ones left out), oldest first.
    private var recent: [Letterbox.Frame] = []
    /// Samples, and seconds of playing, since the lit area last grew.
    private var steadySamples = 0, steadyTime = 0.0
    private var lastTime: Double?
    private var area: CGRect?
    /// How many frames back the area is taken over. At a few samples a second to start with and one a second
    /// after, the first forty are about half a minute; doubled each time the picture outgrew the crop.
    private(set) var memory = LetterboxTracker.shortMemory

    static let shortMemory = 40, longMemory = 1280
    /// A side this close to the frame's edge (as a fraction) is at the edge; a difference this small isn't one.
    static let near = 0.012

    /// `remembered`: the crop found the last time this video played, used until this play says otherwise.
    init(remembered: CGRect? = nil) { crop = Letterbox.valid(remembered) ?? Letterbox.whole }

    /// Takes one frame's findings (nil: a dark frame) at `time` seconds into the video.
    /// Returns the new crop when it changes.
    mutating func add(_ frame: Letterbox.Frame?, at time: Double) -> CGRect? {
        // time that passed while playing on (a seek, or a pause, doesn't count as watching the bars hold still)
        if let last = lastTime, time > last, time - last < 3 { steadyTime += time - last }
        lastTime = time
        guard let frame else { return nil }
        let grew = Self.outgrows(frame.box, crop)
        if grew { memory = min(memory * 2, Self.longMemory) }
        recent.append(frame)
        if recent.count > memory { recent.removeFirst(recent.count - memory) }
        let now = recent.dropFirst().reduce(recent[0].box) { $0.union($1.box) }
        if let was = area, !Self.outgrows(now, was) { steadySamples += 1 } else { steadySamples = 0; steadyTime = 0 }
        area = now

        let bars = Self.tidy(cut(from: now)) ?? Letterbox.whole
        // picture outside what's shown: show it at once
        if grew { return change(to: Self.tidy(crop.union(bars)) ?? Letterbox.whole) }
        // bars that have held still for a moment
        guard steadySamples >= 6, steadyTime >= 1.5 else { return nil }
        return change(to: bars)
    }

    /// The lit area, cut back to the frame's edge on sides where no recent frame ended like a picture there.
    /// Bars come in pairs, so a side without its own evidence (the bottom of a night scene) is cut as far as
    /// the opposite one is, when that one has it.
    private func cut(from area: CGRect) -> CGRect {
        func seen(_ side: Letterbox.Sides, _ at: (CGRect) -> CGFloat) -> Bool {
            recent.contains { $0.edges.contains(side) && abs(at($0.box) - at(area)) <= Self.near }
        }
        func pair(_ a: CGFloat, _ aSeen: Bool, _ b: CGFloat, _ bSeen: Bool) -> (CGFloat, CGFloat) {
            (aSeen ? a : (bSeen ? min(a, b) : 0), bSeen ? b : (aSeen ? min(a, b) : 0))
        }
        let (top, bottom) = pair(area.minY, seen(.top) { $0.minY }, 1 - area.maxY, seen(.bottom) { $0.maxY })
        let (left, right) = pair(area.minX, seen(.left) { $0.minX }, 1 - area.maxX, seen(.right) { $0.maxX })
        return CGRect(x: left, y: top, width: 1 - left - right, height: 1 - top - bottom)
    }

    private mutating func change(to new: CGRect) -> CGRect? {
        guard !Self.same(new, crop) else { return nil }
        crop = new
        return new
    }

    /// `a` has picture beyond `b` on some side.
    static func outgrows(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX < b.minX - near / 2 || a.minY < b.minY - near / 2 || a.maxX > b.maxX + near / 2 || a.maxY > b.maxY + near / 2
    }

    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < near / 2 && abs(a.minY - b.minY) < near / 2 && abs(a.maxX - b.maxX) < near / 2 && abs(a.maxY - b.maxY) < near / 2
    }

    /// An area as a crop: sides near the frame's edge moved onto it, and nil when what's left to cut is too
    /// little to bother with (under 2% of the height and of the width) or the area is an unbelievable sliver.
    static func tidy(_ area: CGRect) -> CGRect? {
        var x0 = area.minX, y0 = area.minY, x1 = area.maxX, y1 = area.maxY
        if x0 <= near { x0 = 0 }
        if y0 <= near { y0 = 0 }
        if x1 >= 1 - near { x1 = 1 }
        if y1 >= 1 - near { y1 = 1 }
        let c = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        guard c.width >= 0.2, c.height >= 0.2, c.width <= 0.98 || c.height <= 0.98 else { return nil }
        return c
    }
}
