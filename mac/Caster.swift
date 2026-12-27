import CoreVideo
import Foundation
import Network

struct Stats { var fps = 0, mbps = 0.0, p50 = 0.0, p95 = 0.0, net = 0.0, enc = 0.0, skipped = 0, target = 0.0, dec = 0.0, uneven = 0, fresh = 0, restarts = 0, moved = 0 }
enum CastState { case connecting, needsNetwork, casting, ended(String) }

/// Connects capture, encoder and link, and keeps the queue between Mac and TV short.
final class Caster {
    var onState: (CastState) -> Void = { _ in }
    var onStats: (Stats) -> Void = { _ in }
    private let q = DispatchQueue(label: "caster", qos: .userInteractive)
    private let quality: Quality, maxInFlight: Int, maxRate: Int
    private var picker: FramePicker
    /// Extra time the TV keeps frames in film mode, in ms.
    private static let filmBuffer: UInt16 = 400
    private var dec: [Double] = []
    private let size: (Int, Int)
    /// One entry per sent frame when tracing: source number and times in ms (capture, encoded, received, decoded, shown), bytes.
    private(set) var trace: [Int64: [Double]] = [:]
    private let tracing: Bool
    private var activity: NSObjectProtocol?
    private var sourceIndex = 0, fresh = 0, restarts = 0, moved = 0, lastMark: UInt64 = 0, slowFor = 0, gap: Int64 = 0
    private let keepAlive = KeepAlive()
    private let cursor = CursorTracker()
    private var cadence: DispatchSourceTimer?, shown: [Int64] = []
    private var source: FrameSource, link: Link?, enc: Encoder?, timer: DispatchSourceTimer?
    private var inFlight: [Int64] = [], started: [Int64: Int64] = [:]
    /// Frames that look like the one before them. The TV may repeat or drop these unseen.
    private var stills: Set<Int64> = []
    private var pending: (CVPixelBuffer, Int64, Bool)?, last: CVPixelBuffer?
    private var lastTs: Int64 = 0, lastFrameAt: Int64 = 0, needKey = true
    private var rate: Int, offset: Int64 = 0, rtts: [(Int64, Int64)] = []
    private var lat: [Double] = [], net: [Double] = [], encMs: [Double] = [], bytes = 0, skipped = 0, ticks = 0
    private var done = false

    init(_ quality: Quality, test: Bool, maxInFlight: Int? = nil, maxMbps: Double? = nil, testFps: Double? = nil, heavy: Bool = false, compare: Bool = false, trace: Bool = false) {
        tracing = trace
        self.quality = quality
        size = quality.size
        picker = FramePicker(fps: quality.fps)
        self.maxInFlight = maxInFlight ?? quality.maxInFlight
        maxRate = maxMbps.map { Int($0 * 1e6) } ?? quality.maxRate
        rate = maxRate * 3 / 5
        source = test ? TestSource(size: size, fps: testFps ?? Double(quality.fps), heavy: heavy, compare: compare) : ScreenSource(size: size)
    }

    func start(_ ep: NWEndpoint, psk: Data) {
        q.async { [self] in
            let l = Link(ep, psk: psk, queue: q)
            link = l
            l.onWaiting = { [weak self] in self?.onState(.needsNetwork) }
            l.onReady = { [weak self] in self?.ready() }
            l.onMessage = { [weak self] t, a, b in self?.message(t, a, b) }
            l.onClose = { [weak self] why in self?.finish(why) }
            onState(.connecting)
            l.start()
        }
    }

    func stop() { q.async { self.finish("") } }

    private func finish(_ why: String) {
        if done { return }
        done = true
        timer?.cancel()
        cadence?.cancel()
        cursor.stop()
        keepAlive.stop()
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        source.stop()
        link?.close(why)
        enc?.stop()
        pending = nil; last = nil
        onState(.ended(why))
    }

    private func ready() {
        do {
            let e = try Encoder(quality, bitrate: rate)
            e.onFrame = { [weak self] ts, d, k in self?.q.async { self?.encoded(ts, d, k) } }
            enc = e
        } catch { return finish("Video encoder failed: \(error)") }
        var c = Data([quality.hevc ? 1 : 0])
        c.be(UInt16(size.0)); c.be(UInt16(size.1)); c.append(UInt8(quality.fps)); c.append(tracing ? 1 : 0); c.be(quality.film ? Self.filmBuffer : 0)
        link?.send(1, c)
        // The first look at a frame waits about 4 ms for the graphics chip to finish it, so it happens on the capture queue.
        // Picking needs to notice anything as large as a letter.
        let step = quality.picks ? 4 : 8
        source.start(video: { [weak self] pb, ts in let mark = fingerprint(pb, every: step); self?.q.async { self?.frame(pb, ts, mark) } },
                     audio: { [weak self] d, ts in
                         var m = Data(capacity: d.count + 8)
                         m.be(ts); m.append(d)
                         self?.q.async { self?.link?.send(3, m) }
                     },
                     failed: { [weak self] why in self?.q.async { self?.finish(why) } })
        if source is ScreenSource { keepAlive.start() }
        cursor.start(streamWidth: size.0, position: { [weak self] d in self?.q.async { self?.link?.send(5, d) } },
                     image: { [weak self] d in self?.q.async { self?.link?.send(6, d) } })
        // The TV decoder holds a frame until more data arrives. While the screen is changing, keep
        // frames coming by repeating the last one. Repeats are tiny and also sharpen the picture.
        let f = DispatchSource.makeTimerSource(flags: .strict, queue: q)
        f.setEventHandler { [weak self] in self?.fill() }
        cadence = f
        f.resume()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: 0.1)
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
        // Without this, macOS slows the timers of an app whose window is covered.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "Casting")
        onState(.casting)
    }

    private func frame(_ pb: CVPixelBuffer, _ ts: Int64, _ mark: UInt64) {
        if done { return }
        fresh += 1
        last = pb
        let still = mark == lastMark
        if !still { moved += 1; lastMark = mark }
        if quality.picks, !picker.take(ts, changed: !still) { return }
        let now = nowUs()
        gap = now - lastFrameAt
        lastFrameAt = now
        sourceIndex += 1
        if inFlight.count >= maxInFlight {
            // Skipping before encoding keeps the stream decodable. The newest frame waits its turn.
            skipped += 1
            pending = (pb, ts, still && pending?.2 ?? true)
        } else { encode(pb, ts, still) }
        // While frames arrive steadily, repeat only if the next one is so late that the TV may run out of spares. Otherwise keep the rhythm.
        // At 30 the time between frames varies on purpose (a film gives 33 and 50 ms), so wait for the longer one.
        let wait = quality.picks ? 56_000 : gap < 40_000 ? 45_000 : 17_000
        cadence?.schedule(deadline: .now() + .microseconds(wait), leeway: .nanoseconds(0))
    }

    private func fill() {
        let now = nowUs()
        guard let l = last, needKey || now - lastFrameAt < 500_000 else { return }
        if pending == nil, inFlight.count < maxInFlight { encode(l, now, true) }
        cadence?.schedule(deadline: .now() + .microseconds(quality.interval), leeway: .nanoseconds(0))
    }

    private func encode(_ pb: CVPixelBuffer, _ t: Int64, _ still: Bool) {
        let ts = max(t, lastTs + 1)
        lastTs = ts
        inFlight.append(ts)
        started[ts] = nowUs()
        if still { stills.insert(ts) }
        if tracing { trace[ts] = [Double(sourceIndex), Double(ts) / 1000, 0, 0, 0, 0, 0] }
        enc?.encode(pb, ts: ts, key: needKey)
        needKey = false
    }

    private func encoded(_ ts: Int64, _ d: Data?, _ key: Bool) {
        if let s = started.removeValue(forKey: ts) { encMs.append(Double(nowUs() - s) / 1000) }
        let still = stills.remove(ts) != nil
        guard let d else { inFlight.removeAll { $0 == ts }; return flush() }
        var m = Data(capacity: d.count + 9)
        m.append((key ? 1 : 0) | (still ? 2 : 0))
        m.be(ts)
        m.append(d)
        bytes += m.count
        if tracing { trace[ts]?[2] = Double(nowUs()) / 1000; trace[ts]?[6] = Double(m.count) }
        link?.send(2, m)
    }

    private func flush() {
        if let p = pending, inFlight.count < maxInFlight { pending = nil; encode(p.0, p.1, p.2) }
    }

    private func message(_ type: UInt8, _ a: Int64, _ b: Int64) {
        if tracing, let k = [12: 3, 14: 4, 13: 5][Int(type)] { trace[a]?[k] = Double(b - offset) / 1000 }
        switch type {
        case 10:
            let now = nowUs(), rtt = now - a
            rtts.append((rtt, b - (a + rtt / 2)))
            if rtts.count > 40 { rtts.removeFirst() }
            offset = rtts.min { $0.0 < $1.0 }!.1
        case 11:
            needKey = true
            cadence?.schedule(deadline: .now(), leeway: .nanoseconds(0))
        case 12:
            inFlight.removeAll { $0 <= a }
            net.append(Double(b - offset - a) / 1000)
            flush()
        case 14: dec.append(Double(b - offset - a) / 1000)
        case 13:
            shown.append(b)
            lat.append(Double(b - offset - a) / 1000)
        default: break
        }
    }

    private func tick() {
        var p = Data(); p.be(nowUs()); link?.send(4, p)
        ticks += 1
        guard ticks % 10 == 0 else { return }
        func pct(_ v: [Double], _ k: Double) -> Double { v.isEmpty ? 0 : v.sorted()[min(v.count - 1, Int(Double(v.count) * k))] }
        let slow: Int64 = quality.picks ? 59_000 : 25_000
        onStats(Stats(fps: lat.count, mbps: Double(bytes) * 8 / 1e6, p50: pct(lat, 0.5), p95: pct(lat, 0.95), net: pct(net, 0.5),
                      enc: pct(encMs, 0.5), skipped: skipped, target: Double(rate) / 1e6, dec: pct(dec, 0.5),
                      uneven: zip(shown, shown.dropFirst()).filter { $1 - $0 > slow || $1 - $0 < 8_000 }.count, fresh: fresh, restarts: restarts, moved: moved))
        moved = 0
        // Capture should always run at 60. If it does not, renew the animation: at once, then less and less often.
        slowFor = ticks > 20 && fresh < 50 && source is ScreenSource ? slowFor + 1 : 0
        if slowFor > 0, slowFor.nonzeroBitCount == 1 { restarts += 1; keepAlive.restart() }
        fresh = 0
        let old = rate
        if skipped > 3 || pct(net, 0.5) > quality.slowTrip { rate = max(quality.minRate, rate * 3 / 4) } else if skipped == 0 { rate = min(maxRate, rate * 11 / 10) }
        if rate != old { enc?.setBitrate(rate) }
        lat = []; shown = Array(shown.suffix(1)); dec = []; net = []; encMs = []; bytes = 0; skipped = 0
    }
}
