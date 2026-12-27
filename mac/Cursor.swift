import AppKit

/// Reads the pointer 120 times a second and reports moves and shape changes.
final class CursorTracker {
    private let q = DispatchQueue(label: "cursor", qos: .userInteractive)
    private var timer: DispatchSourceTimer?, shapeTimer: Timer?
    private var last = CGPoint(x: -1, y: -1), settle = 0, shape = Data()
    private let bounds = CGDisplayBounds(CGMainDisplayID())

    /// `position` gets time and message body. `image` gets a message body.
    func start(streamWidth: Int, position: @escaping (Data) -> Void, image: @escaping (Data) -> Void) {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: q)
        t.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .nanoseconds(0))
        t.setEventHandler { [weak self] in
            guard let self, let p = CGEvent(source: nil)?.location else { return }
            if p != self.last { self.last = p; self.settle = 12 }
            guard self.settle > 0 else { return }
            self.settle -= 1
            var d = Data(capacity: 12)
            d.be(nowUs())
            let x = (p.x - self.bounds.minX) / self.bounds.width, y = (p.y - self.bounds.minY) / self.bounds.height
            let inside = (0...1).contains(x) && (0...1).contains(y)
            d.be(inside ? UInt16(x * 65534) : 0xffff)
            d.be(inside ? UInt16(y * 65534) : 0)
            position(d)
        }
        timer = t
        t.resume()
        let k = Double(streamWidth) / bounds.width
        DispatchQueue.main.async {
            let s = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
                guard let self, let c = NSCursor.currentSystem else { return }
                let px = c.image.representations.filter { $0.pixelsWide >= Int(c.image.size.width * 2) }.min { $0.pixelsWide < $1.pixelsWide }
                guard let cg = (px as? NSBitmapImageRep)?.cgImage ?? c.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
                var d = Data()
                for v in [c.hotSpot.x * k, c.hotSpot.y * k, c.image.size.width * k, c.image.size.height * k] { d.be(Float(v).bitPattern) }
                d.append(png)
                if d != self.shape { self.shape = d; image(d) }
            }
            RunLoop.main.add(s, forMode: .common)
            self.shapeTimer = s
        }
    }

    func stop() {
        timer?.cancel(); timer = nil
        DispatchQueue.main.async { self.shapeTimer?.invalidate() }
    }
}
