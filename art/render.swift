import AppKit
import SwiftUI
// Renders the app icon and the TV banner from the same mark as the app window.
@MainActor func save<V: View>(_ v: V, _ w: CGFloat, _ h: CGFloat, _ p: String) {
    let r = ImageRenderer(content: v.frame(width: w, height: h)); r.scale = 1
    try! NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: p))
}
struct Face: View { var body: some View { ZStack { brand; RadialGradient(colors: [.white.opacity(0.3), .clear], center: .topLeading, startRadius: 0, endRadius: 700) } } }
@main struct R { @MainActor static func main() {
    let icon = ZStack { Face().clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous)).frame(width: 824, height: 824).shadow(color: .black.opacity(0.3), radius: 12, y: 10)
        Mark(live: false).frame(width: 470, height: 395) }
    save(icon, 1024, 1024, "icon.png")
    save(HStack(spacing: 34) { Mark(live: false).frame(width: 150, height: 126)
        Text("MacCast").font(.system(size: 78, weight: .bold, design: .rounded)).foregroundStyle(.white) }
        .frame(width: 640, height: 360).background(Face()), 640, 360, "banner.png")
} }
