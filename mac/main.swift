import AppKit
import Network
import SwiftUI

let psk = try! Data(contentsOf: Bundle.main.url(forResource: "key", withExtension: "bin")!)
let args = CommandLine.arguments
func opt(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

func line(_ s: Stats) -> String {
    String(format: "fps %2d  delay p50 %5.1f p95 %5.1f ms  arrive %5.1f  decoded %5.1f  encode %4.1f  %5.1f Mbps (target %4.1f)  skipped %d  uneven %d  captured %d  restarts %d",
           s.fps, s.p50, s.p95, s.net, s.dec, s.enc, s.mbps, s.target, s.skipped, s.uneven, s.fresh, s.restarts)
}

/// Log of the latest session only. Starts over at 1 MB, so it never grows beyond that.
final class SessionLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MacCast.log")
    private let h: FileHandle?
    private var size = 0
    private let time = DateFormatter()
    init() {
        time.dateFormat = "HH:mm:ss"
        try? Data().write(to: Self.url)
        h = try? FileHandle(forWritingTo: Self.url)
    }
    func add(_ s: String) {
        if size > 1_000_000 { try? h?.truncate(atOffset: 0); size = 0 }
        let d = Data("\(time.string(from: Date())) \(s)\n".utf8)
        size += d.count
        h?.write(d)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
}

Encoder.lowLatency = !args.contains("--no-ll")
if let c = opt("--class") {
    Link.serviceClass = ["voice": .interactiveVoice, "video": .interactiveVideo, "best": .bestEffort, "data": .responsiveData, "signal": .signaling][c]!
}

if let path = opt("--bench") {
    // Counts captured frames per second. Nothing is stored or sent.
    FileManager.default.createFile(atPath: path, contents: nil)
    let out = FileHandle(forWritingAtPath: path)!
    let act = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "bench")
    let s = ScreenSource(size: fittedSize()), lock = NSLock()
    var n = 0, distinct = 0, lastHash = 0
    let keep = KeepAlive()
    if args.contains("--keepalive") { _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory); NSApp.finishLaunching(); keep.start() }
    // Hash of one row through the middle of the screen: tells whether the content itself moved.
    func hash(_ pb: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0), bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let row = CVPixelBufferGetBaseAddressOfPlane(pb, 0)! + h / 2 * bpr + w / 4
        var x = Hasher(); x.combine(bytes: UnsafeRawBufferPointer(start: row, count: w / 2)); return x.finalize()
    }
    s.start(video: { pb, _ in let v = hash(pb); lock.lock(); n += 1; if v != lastHash { distinct += 1; lastHash = v }; lock.unlock() }, audio: { _ in }, failed: { e in out.write(Data("\(e)\n".utf8)); exit(1) })
    var k = 0, statuses: [Int: Int] = [:]
    if args.contains("--hide") { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { NSApp.hide(nil) } }
    s.onStatus = { v in lock.lock(); statuses[v, default: 0] += 1; lock.unlock() }
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
        lock.lock(); let f = n, st = statuses, dd = distinct; n = 0; distinct = 0; statuses = [:]; lock.unlock()
        out.write(Data("\(Int(Date().timeIntervalSince1970)) new \(f) moved \(dd) statuses \(st.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" })\n".utf8))
        k += 1
        if k >= Int(opt("--secs") ?? "20")! { _ = act; s.stop(); exit(0) }
    }
    RunLoop.main.run()
}

if let secs = opt("--test") ?? opt("--screen") {
    // Headless run that writes measurements to a file.
    let out = FileHandle(forWritingAtPath: opt("--log") ?? "/dev/stdout")!
    func log(_ s: String) { out.write(Data((s + "\n").utf8)) }
    let c = Caster(test: opt("--test") != nil, hevc: opt("--codec") != "h264", maxInFlight: Int(opt("--inflight") ?? "10")!,
                   maxMbps: Int(opt("--mbps") ?? "20")!, testFps: Double(opt("--fps") ?? "60")!,
                   heavy: args.contains("--heavy"), trace: opt("--trace") != nil)
    c.onState = { s in log("\(s)"); if case .ended = s {
        if let p = opt("--trace") {
            let rows = c.trace.sorted { $0.key < $1.key }.map { $0.value.map { String(format: "%.2f", $0) }.joined(separator: ",") }
            try? rows.joined(separator: "\n").write(toFile: p, atomically: true, encoding: .utf8)
        }
        exit(0)
    } }
    c.onStats = { s in log(line(s)) }
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    c.start(.hostPort(host: NWEndpoint.Host(opt("--host")!), port: 47800), psk: psk)
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(secs)!) { c.stop() }
    RunLoop.main.run()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
let model = Model(autostart: args.contains("--autostart"))
let menus = Menus(model)
menus.install()
let win = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
win.title = "MacCast"
win.titlebarAppearsTransparent = true
win.titleVisibility = .hidden
win.isMovableByWindowBackground = true
win.standardWindowButton(.zoomButton)?.isHidden = true
win.appearance = NSAppearance(named: .darkAqua)
win.contentView = NSHostingView(rootView: MainView(m: model))
win.center()
win.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()
