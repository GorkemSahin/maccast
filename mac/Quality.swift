import CoreGraphics
import CoreVideo
import Foundation

/// What the person chose, and everything that follows from it. H.264 can only be chosen on the command line, for measurements.
/// Other files ask here instead of assuming 1080p at 60.
struct Quality: Equatable {
    var height = 1080, fps = 60, hevc = true, film = true

    static let heights = [720, 1080], rates = [30, 60]

    /// Largest even size with the display's shape that fits in 1920x1080 or 1280x720.
    var size: (Int, Int) {
        let id = CGMainDisplayID()
        let w = Double(CGDisplayPixelsWide(id)), h = Double(CGDisplayPixelsHigh(id))
        let k = min(Double(height) * 16 / 9 / w, Double(height) / h)
        return (Int(w * k / 2) * 2, Int(h * k / 2) * 2)
    }

    /// Time between frames in microseconds.
    var interval: Int { 1_000_000 / fps }

    /// Highest bitrate. Fewer frames need more bits each. H.264 needs about a third more than HEVC for the same picture.
    var maxRate: Int {
        Int((film ? 25e6 : 20e6) * (height > 720 ? 1 : 0.55) * (fps > 30 ? 1 : 0.7) * (hevc ? 1 : 1.3))
    }
    var minRate: Int { min(3_000_000, maxRate / 4) }

    /// Frames on their way to the TV before new ones are skipped: half a second for film, a sixth of a second for fast.
    var maxInFlight: Int { fps / (film ? 2 : 6) }

    /// A usual network trip above this many ms means the link is too full. The film buffer can hide more.
    var slowTrip: Double { film ? 120 : 45 }

    /// At 60 every captured frame is sent. At 30, FramePicker chooses.
    var picks: Bool { fps < 60 }

    static var saved: Quality {
        let d = UserDefaults.standard, h = d.integer(forKey: "height"), f = d.integer(forKey: "fps")
        return Quality(height: heights.contains(h) ? h : 1080, fps: rates.contains(f) ? f : 60, film: d.object(forKey: "film") as? Bool ?? true)
    }
    func save() {
        let d = UserDefaults.standard
        d.set(height, forKey: "height"); d.set(fps, forKey: "fps"); d.set(film, forKey: "film")
    }

}

/// Chooses which captured frames to send when the stream is slower than the screen.
/// It sends a frame when the picture changes, so a 30 or 24 fps video goes out exactly in its own rhythm. A fixed timer would
/// drift against the video and show some pictures twice and others not at all.
struct FramePicker {
    let fps: Double
    private var credit = 1.0, last: Int64 = 0
    init(fps: Int) { self.fps = Double(fps) }

    mutating func take(_ ts: Int64, changed: Bool) -> Bool {
        credit = min(1.5, credit + Double(max(0, ts - last)) / 1e6 * fps)
        last = ts
        // A little below 1, because capture times wobble and a film at 24.0 would otherwise miss its turn.
        guard changed, credit >= 0.9 else { return false }
        credit = max(0, credit - 1)
        return true
    }
}

/// A number that changes when the picture changes, for the log. ScreenCaptureKit's own list of changed areas also names
/// areas that were drawn again with the same content. Looks at some rows only, and leaves out the lowest rows, where KeepAlive runs.
func fingerprint(_ pb: CVPixelBuffer, every step: Int) -> UInt64 {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    var x = SIMD8<UInt64>(repeating: 1)
    for (plane, step, skip) in [(0, step, 8), (1, step * 2, 4)] {
        guard let p = CVPixelBufferGetBaseAddressOfPlane(pb, plane) else { continue }
        let row = CVPixelBufferGetBytesPerRowOfPlane(pb, plane), blocks = CVPixelBufferGetWidth(pb) / 64
        for r in stride(from: step / 2, to: CVPixelBufferGetHeightOfPlane(pb, plane) - skip, by: step) {
            for i in 0..<blocks { x = ((x &<< 5) | (x &>> 59)) &+ (p + r * row + i * 64).loadUnaligned(as: SIMD8<UInt64>.self) }
        }
    }
    return (0..<8).reduce(1) { ($0 ^ x[$1]) &* 0x9E37_79B9_7F4A_7C15 }
}
