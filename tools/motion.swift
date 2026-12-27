import AppKit
import QuartzCore
// Shows moving stripes for testing. Usage: motion <kind> <seconds>
// small = 320x40 bar, big = 900x560 stripes, ca = the same but drawn by the system, full = enters full screen after 4 s
let kind = CommandLine.arguments[1], secs = Double(CommandLine.arguments[2])!
let app = NSApplication.shared; app.setActivationPolicy(kind == "full" ? .regular : .accessory)
let sc = NSScreen.main!, big = kind != "small"
let r = big ? NSRect(x: sc.frame.midX - 450, y: sc.frame.midY - 280, width: 900, height: 560) : NSRect(x: sc.frame.maxX - 330, y: sc.visibleFrame.minY + 10, width: 320, height: 40)
let full = kind == "full"
let w = NSWindow(contentRect: r, styleMask: full ? [.titled, .resizable] : .borderless, backing: .buffered, defer: false)
if full { w.collectionBehavior = [.fullScreenPrimary] } else { w.level = .screenSaver; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary] }; w.backgroundColor = .black; w.ignoresMouseEvents = true; w.contentView!.wantsLayer = true
let l = CALayer(); l.frame = CGRect(x: 0, y: 0, width: big ? 1800 : 20, height: r.height)
if big { for i in 0..<30 { let s = CALayer(); s.frame = CGRect(x: Double(i) * 60, y: 0, width: 30, height: 560); s.backgroundColor = NSColor(hue: Double(i) / 30, saturation: 0.7, brightness: 0.9, alpha: 1).cgColor; l.addSublayer(s) } } else { l.backgroundColor = NSColor.white.cgColor }
w.contentView!.layer!.addSublayer(l); w.orderFrontRegardless()
final class D: NSObject { var x = 0.0; @objc func t(_ k: CADisplayLink) { x += 4; CATransaction.begin(); CATransaction.setDisableActions(true); l.position.x = big ? 900 - x.truncatingRemainder(dividingBy: 900) : x.truncatingRemainder(dividingBy: 300); CATransaction.commit() } }
let d = D()
if kind == "ca" { let a = CABasicAnimation(keyPath: "position.x"); a.fromValue = 900; a.toValue = 0; a.duration = 3.75; a.repeatCount = .infinity; l.add(a, forKey: "a") }
else { w.contentView!.displayLink(target: d, selector: #selector(D.t)).add(to: .main, forMode: .common) }
DispatchQueue.main.asyncAfter(deadline: .now() + secs) { exit(0) }
if full { app.activate(ignoringOtherApps: true); DispatchQueue.main.asyncAfter(deadline: .now() + 4) { w.toggleFullScreen(nil) } }
app.run()
