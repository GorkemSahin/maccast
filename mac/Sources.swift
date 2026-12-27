import AVFoundation
import CoreGraphics
import Foundation
import ScreenCaptureKit

protocol FrameSource: AnyObject {
    func start(video: @escaping (CVPixelBuffer, Int64) -> Void, audio: @escaping (Data, Int64) -> Void,
               failed: @escaping (String) -> Void)
    func stop()
}

/// Capture settings that the benchmark compares.
struct CaptureTuning { var interval = 0, depth = 6 }

final class ScreenSource: NSObject, FrameSource, SCStreamOutput, SCStreamDelegate {
    private let size: (Int, Int)
    private let tuning: CaptureTuning
    private var stream: SCStream?
    var onStatus: ((Int) -> Void)?
    private var stopped = false
    private var video: (CVPixelBuffer, Int64) -> Void = { _, _ in }
    private var audio: (Data, Int64) -> Void = { _, _ in }
    private var failed: (String) -> Void = { _ in }
    init(size: (Int, Int), tuning: CaptureTuning = CaptureTuning()) { self.size = size; self.tuning = tuning }

    func start(video: @escaping (CVPixelBuffer, Int64) -> Void, audio: @escaping (Data, Int64) -> Void, failed: @escaping (String) -> Void) {
        self.video = video; self.audio = audio; self.failed = failed
        Task {
            do {
                let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let d = c.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? c.displays.first else {
                    return failed("No display found")
                }
                let cfg = SCStreamConfiguration()
                cfg.width = size.0
                cfg.height = size.1
                // A 1/60 limit on a 60 Hz screen can reject frames that arrive slightly early, so only limit faster screens.
                let hz = CGDisplayCopyDisplayMode(CGMainDisplayID())?.refreshRate ?? 60
                cfg.minimumFrameInterval = tuning.interval > 0 ? CMTime(value: 1, timescale: CMTimeScale(tuning.interval)) : hz > 61 ? CMTime(value: 1, timescale: 60) : .zero
                cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                cfg.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
                cfg.colorSpaceName = CGColorSpace.itur_709
                cfg.queueDepth = tuning.depth
                cfg.showsCursor = false   // sent separately, see Cursor.swift
                cfg.capturesAudio = true
                cfg.sampleRate = 48000
                cfg.channelCount = 2
                let s = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "cap.v", qos: .userInteractive))
                try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: DispatchQueue(label: "cap.a", qos: .userInteractive))
                try await s.startCapture()
                if stopped { try? await s.stopCapture() } else { stream = s }
            } catch {
                failed("Screen capture failed: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        stopped = true
        let s = stream
        stream = nil
        Task { try? await s?.stopCapture() }
    }

    func stream(_ s: SCStream, didStopWithError e: Error) { if !stopped { failed((e as NSError).code == SCStreamError.userStopped.rawValue ? "" : "Screen capture stopped: \(e.localizedDescription)") } }

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen {
            guard let a = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = a[.status] as? Int, ({ onStatus?(raw); return true }()), raw == SCFrameStatus.complete.rawValue, let pb = sb.imageBuffer else { return }
            let t = CMTimeConvertScale(sb.presentationTimeStamp, timescale: 1_000_000, method: .default).value
            video(pb, min(t, nowUs()))
        } else if type == .audio {
            try? sb.withAudioBufferList { list, _ in
                guard let l = list.first, let lp = l.mData?.assumingMemoryBound(to: Float.self) else { return }
                let r = list.count > 1 ? list[1] : l
                let rp = r.mData!.assumingMemoryBound(to: Float.self)
                let n = Int(l.mDataByteSize) / 4
                var out = Data(count: n * 4)
                out.withUnsafeMutableBytes { b in
                    let o = b.bindMemory(to: Int16.self)
                    for i in 0..<n {
                        o[i * 2] = Int16(max(-1, min(1, lp[i])) * 32767).littleEndian
                        o[i * 2 + 1] = Int16(max(-1, min(1, rp[i])) * 32767).littleEndian
                    }
                }
                audio(out, CMTimeConvertScale(sb.presentationTimeStamp, timescale: 1_000_000, method: .default).value)
            }
        }
    }
}

/// `heavy` scrolls a dense page of text-like marks. Otherwise: moving bars plus a noise strip, so the link can be tested without capturing the screen.
final class TestSource: FrameSource {
    private let size: (Int, Int)
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private let fps: Double
    private let heavy: Bool
    private var page: [UInt8] = []
    var cuts = CommandLine.arguments.contains("--cuts")
    /// Upper block moves 60 times a second, lower block 30 times at the same speed. If both look alike, the TV does not show 60.
    private let compare: Bool
    init(size: (Int, Int), fps: Double, heavy: Bool = false, compare: Bool = false) { self.size = size; self.fps = fps; self.heavy = heavy; self.compare = compare }

    func start(video: @escaping (CVPixelBuffer, Int64) -> Void, audio: @escaping (Data, Int64) -> Void, failed: @escaping (String) -> Void) {
        let (w, h) = size
        CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pool)
        if heavy {
            // Rows of short dark strokes on white, like small text.
            page = [UInt8](repeating: 230, count: w * h * 2)
            var g = SystemRandomNumberGenerator()
            for line in stride(from: 4, to: h * 2 - 14, by: 18) {
                var x = 20
                while x < w - 20 {
                    if Int.random(in: 0..<7, using: &g) > 0 {
                        for y in 0..<12 where Bool.random(using: &g) { for k in 0..<Int.random(in: 1...6, using: &g) { page[(line + y) * w + x + k] = 30 } }
                    }
                    x += 8
                }
            }
        }
        var n = 0
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: DispatchQueue(label: "test", qos: .userInteractive))
        // Runs at 60 and skips turns, because a real screen can only change on a refresh: 24 fps becomes 2, 3, 2, 3 refreshes.
        t.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .nanoseconds(0))
        var turn = 0.0
        let share = min(1, fps / 60)
        t.setEventHandler { [weak self] in
            turn += share
            guard turn >= 1 - 1e-6 else { return }
            turn -= 1
            var pb: CVPixelBuffer?
            guard let p = self?.pool, CVPixelBufferPoolCreatePixelBuffer(nil, p, &pb) == kCVReturnSuccess, let pb else { return }
            CVPixelBufferLockBaseAddress(pb, [])
            let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!, ys = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            if let self, self.heavy {
                self.page.withUnsafeBytes { p in for r in 0..<h { memcpy(y + r * ys, p.baseAddress! + ((r + n * 6 + (self.cuts ? n / 40 * 977 : 0)) % (h * 2)) * w, w) } }
            } else if self?.compare == true {
                memset(y, 24, ys * h)
                let side = h / 4, span = w + side
                for (top, k) in [(h / 6, n), (h * 7 / 12, n / 2 * 2)] {
                    let x = (k * 10) % span - side, a = max(0, x), b = min(w, x + side)
                    if b > a { for r in top..<(top + side) { memset(y + r * ys + a, 225, b - a) } }
                }
            } else { for r in 0..<h {
                memset(y + r * ys, 40 + Int32((r / 60) % 4) * 30, w)
                memset(y + r * ys + (n * 12 + r) % (w - 120), 220, 120)
            }
            for r in 0..<64 { arc4random_buf(y + r * ys, 256) } }
            memset(CVPixelBufferGetBaseAddressOfPlane(pb, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * h / 2)
            CVPixelBufferUnlockBaseAddress(pb, [])
            n += 1
            video(pb, nowUs())
        }
        timer = t
        t.resume()
    }
    func stop() { timer?.cancel(); timer = nil }
}
