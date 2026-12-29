import AppKit
import Network
import SwiftUI

final class Model: ObservableObject {
    enum Phase { case searching, ready, permission, connecting, casting }
    @Published var phase = Phase.searching
    @Published var note: String?
    @Published var waitingForNetwork = false
    @Published var stats: Stats?
    /// Film: about half a second behind, steadier and sharper. Fast: as little delay as possible.
    /// Remembered between launches. A change while casting reconnects, which takes about a second.
    @Published var quality = Quality.saved {
        didSet {
            guard quality != oldValue else { return }
            quality.save()
            if phase == .casting { again = true; caster?.stop() }
        }
    }
    @Published private(set) var testing = false
    private var again = false
    @Published private(set) var devices: [Device] = []
    /// Where the picture goes, or would go. Stays the same during a cast, even if the network forgets the device for a moment.
    @Published private(set) var tv: Device?
    private var caster: Caster?
    private let browser = NWBrowser(for: .bonjour(type: "_maccast._tcp", domain: nil), using: .tcp)

    init(autostart: Bool = false) {
        var auto = autostart
        browser.browseResultsChangedHandler = { [weak self] r, _ in
            guard let self else { return }
            self.devices = Device.list(r)
            if !self.active { self.tv = Device.pick(self.devices, saved: Device.saved) }
            if self.phase == .searching || self.phase == .ready { self.phase = self.tv == nil ? .searching : .ready }
            guard auto, self.phase == .ready else { return }
            auto = false
            // Another device may answer first. Give the chosen one a moment.
            let wait = Device.saved == nil || Device.saved == self.tv?.name ? 0 : 2.0
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { if self.phase == .ready { self.press() } }
        }
        browser.start(queue: .main)
    }

    var active: Bool { phase == .casting || phase == .connecting }

    /// A change while casting moves the picture to the other device, which takes about a second.
    func choose(_ d: Device) {
        Device.saved = d.name
        guard d != tv else { return }
        tv = d
        if phase == .casting { again = true; caster?.stop() }
    }

    func press() {
        if active { caster?.stop(); return }
        if phase == .permission {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            return
        }
        start(test: false)
    }

    /// Shows two moving blocks on the TV only. Does not use the Mac's screen.
    func motionTest() { if !active { start(test: true) } }

    private func start(test: Bool) {
        guard let tv else { return }
        guard test || CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            phase = .permission
            return
        }
        var q = quality
        if test { q.fps = 60 }   // the test compares 60 with 30
        let c = Caster(q, test: test, compare: test), log = SessionLog()
        log.add("to \(tv.name), \(q.size.0)x\(q.size.1) at \(q.fps) fps, \(q.hevc ? "HEVC" : "H.264"), \(q.film ? "film" : "fast"), up to \(q.maxRate / 1_000_000) Mbps")
        c.onState = { [weak self] s in
            log.add("\(s)")
            DispatchQueue.main.async { self?.apply(s) }
        }
        c.onStats = { [weak self] s in
            log.add(line(s))
            DispatchQueue.main.async { self?.stats = s }
        }
        caster = c
        testing = test
        note = nil
        phase = .connecting
        c.start(tv.endpoint, psk: psk)
    }

    private func apply(_ s: CastState) {
        withAnimation(.snappy) {
            switch s {
            case .connecting: phase = .connecting; waitingForNetwork = false
            case .needsNetwork: phase = .connecting; waitingForNetwork = true
            case .casting: phase = .casting
            case .ended(let why):
                if !again || !why.isEmpty { tv = Device.pick(devices, saved: Device.saved) }
                phase = tv == nil ? .searching : .ready
                note = why.isEmpty ? nil : why
                stats = nil
                if again { again = false; if why.isEmpty { start(test: testing) } }
            }
        }
    }
}

let brand = LinearGradient(colors: [Color(red: 1.0, green: 0.48, blue: 0.35), Color(red: 0.93, green: 0.24, blue: 0.55),
                                    Color(red: 0.45, green: 0.25, blue: 0.95)], startPoint: .topLeading, endPoint: .bottomTrailing)

/// The MacCast mark: a TV with broadcast waves. The waves move while casting.
struct Mark: View {
    var live: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !live)) { t in
            Canvas { g, s in
                let w = s.width, h = s.height * 0.84, lw = w * 0.065
                let frame = CGRect(x: lw / 2, y: lw / 2, width: w - lw, height: h - lw)
                g.stroke(Path(roundedRect: frame, cornerRadius: w * 0.13), with: .color(.white), lineWidth: lw)
                var foot = Path()
                foot.move(to: CGPoint(x: w * 0.32, y: s.height - lw / 2)); foot.addLine(to: CGPoint(x: w * 0.68, y: s.height - lw / 2))
                g.stroke(foot, with: .color(.white), style: StrokeStyle(lineWidth: lw, lineCap: .round))
                let c = CGPoint(x: w * 0.24, y: h * 0.76)
                g.fill(Path(ellipseIn: CGRect(x: c.x - w * 0.045, y: c.y - w * 0.045, width: w * 0.09, height: w * 0.09)), with: .color(.white))
                let phase = t.date.timeIntervalSinceReferenceDate * 1.6
                for i in 0..<3 {
                    var p = Path()
                    p.addArc(center: c, radius: w * (0.15 + 0.125 * Double(i)), startAngle: .degrees(-88), endAngle: .degrees(-2), clockwise: false)
                    let o = live ? 0.35 + 0.65 * max(0, cos((phase - Double(i) / 3) * 2 * .pi)) : 1
                    g.stroke(p, with: .color(.white.opacity(o)), style: StrokeStyle(lineWidth: lw, lineCap: .round))
                }
            }
        }
    }
}

struct MainView: View {
    @ObservedObject var m: Model

    private var title: String {
        switch m.phase {
        case .searching: L("Looking for your TV", "TV aranıyor")
        case .ready: L("Ready", "Hazır")
        case .permission: L("Permission needed", "İzin gerekiyor")
        case .connecting: L("Connecting", "Bağlanıyor")
        case .casting: L("Casting", "Yansıtılıyor")
        }
    }
    private var subtitle: String {
        if let n = m.note, m.phase == .ready || m.phase == .searching { return n }
        switch m.phase {
        case .searching: return L("Open MacCast on the TV.", "TV'de MacCast'i aç.")
        case .ready: return L("Your screen and sound will appear on the TV.", "Ekranın ve sesin TV'ye gelecek.")
        case .permission: return L("Turn on MacCast under Screen Recording, then reopen the app.", "Ekran Kaydı bölümünde MacCast'i aç, sonra uygulamayı yeniden başlat.")
        case .connecting:
            return m.waitingForNetwork ? L("macOS is asking about your local network. Choose Allow.", "macOS yerel ağ izni soruyor. İzin Ver'i seç.")
                : L("This takes a second.", "Bir saniye sürer.")
        case .casting:
            return m.testing ? L("Look at the TV. Does the upper block move more smoothly than the lower one?", "TV'ye bak. Üstteki kare alttakinden daha akıcı mı?")
                : L("Your screen and sound are on the TV.", "Ekranın ve sesin TV'de.")
        }
    }
    private var button: String {
        switch m.phase {
        case .permission: L("Open System Settings", "Sistem Ayarları'nı Aç")
        case .connecting, .casting: L("Stop", "Durdur")
        default: L("Start", "Başlat")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                brand
                RadialGradient(colors: [.white.opacity(0.28), .clear], center: .topLeading, startRadius: 0, endRadius: 320)
                Mark(live: m.phase == .casting).frame(width: 112, height: 94).shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                    .padding(.top, 14)
            }.frame(height: 196)
            VStack(spacing: 6) {
                Text(title).font(.system(size: 22, weight: .semibold, design: .rounded))
                Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(.top, 22).padding(.horizontal, 28)
            if m.phase == .casting {
                HStack(spacing: 8) {
                    cell(m.stats.map { $0.fps == 0 ? "–" : "\($0.fps)" } ?? "–", "fps")
                    cell(m.stats.map { $0.fps == 0 ? "–" : String(format: "%.0f", $0.p50) } ?? "–", L("ms delay", "ms gecikme"))
                    cell(m.stats.map { String(format: "%.1f", $0.mbps) } ?? "–", "Mbps")
                }.padding(.top, 18).padding(.horizontal, 24).transition(.opacity)
            }
            VStack(spacing: 6) {
                Picker("", selection: $m.quality.film) {
                    Text(L("Film", "Film")).tag(true)
                    Text(L("Fast", "Hızlı")).tag(false)
                }.pickerStyle(.segmented).labelsHidden()
                Text(m.quality.film ? L("Best for watching. About half a second behind.", "İzlemek için en iyisi. Yaklaşık yarım saniye geriden gelir.")
                     : L("Best for using the Mac on the TV.", "Mac'i TV'den kullanmak için.")).font(.system(size: 11)).foregroundStyle(.secondary)
                VStack(spacing: 8) {
                    if let tv = m.tv { deviceRow(tv) }
                    row(L("Resolution", "Çözünürlük"), $m.quality.height, Quality.heights.map { ($0, "\($0)p") })
                    row(L("Frames per second", "Saniyedeki kare"), $m.quality.fps, Quality.rates.map { ($0, "\($0)") })
                }.padding(.top, 10)
            }.padding(.top, 18).padding(.horizontal, 24).disabled(m.phase == .connecting)
            Button { m.press() } label: {
                Text(button).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 42)
                    .background(m.active ? AnyShapeStyle(.white.opacity(0.12)) : AnyShapeStyle(brand), in: Capsule())
                    .foregroundStyle(.white).contentShape(Capsule())
            }
            .buttonStyle(.plain).keyboardShortcut(.defaultAction)
            .disabled(m.phase == .searching).opacity(m.phase == .searching ? 0.4 : 1)
            .padding(EdgeInsets(top: 22, leading: 24, bottom: 24, trailing: 24))
        }
        .frame(width: 340).background(Color(red: 0.09, green: 0.08, blue: 0.12)).ignoresSafeArea()
    }

    private func deviceRow(_ tv: Device) -> some View {
        HStack {
            Text(L("Device", "Cihaz")).font(.system(size: 13)).foregroundStyle(.secondary)
            Spacer()
            if m.devices.contains(where: { $0.name != tv.name }) {
                let all = m.devices.contains { $0.name == tv.name } ? m.devices : [tv] + m.devices
                Picker("", selection: Binding(get: { tv.name }, set: { n in all.first { $0.name == n }.map(m.choose) })) {
                    ForEach(all, id: \.name) { Text($0.name).tag($0.name) }
                }.labelsHidden().frame(maxWidth: 190, alignment: .trailing)
            } else {
                Text(tv.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            }
        }.frame(minHeight: 22)
    }

    private func row<T: Hashable>(_ label: String, _ value: Binding<T>, _ choices: [(T, String)]) -> some View {
        HStack {
            Text(label).font(.system(size: 13)).foregroundStyle(.secondary)
            Spacer()
            Picker(label, selection: value) { ForEach(choices, id: \.0) { Text($0.1).tag($0.0) } }
                .pickerStyle(.segmented).labelsHidden().frame(width: 150)
        }
    }

    private func cell(_ v: String, _ l: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
            Text(l).font(.system(size: 11)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 10).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}
