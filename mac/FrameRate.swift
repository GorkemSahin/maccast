import Foundation

/// Writes the frame rate into an HEVC sequence header (SPS). The Mac's HEVC encoder leaves it out, and a TV may then take the
/// stream for a 24 fps film. Returns nil if the header has something this code does not know; then send it as it was.
func withFrameRate(_ sps: Data, fps: UInt32) -> Data? {
    // Take out the emulation prevention bytes (00 00 03 -> 00 00).
    var raw: [UInt8] = [], zeros = 0
    for b in sps {
        if zeros >= 2, b == 3 { zeros = 0; continue }
        zeros = b == 0 ? zeros + 1 : 0
        raw.append(b)
    }
    var bits = raw.flatMap { b in (0..<8).map { b >> (7 - UInt8($0)) & 1 } }
    guard let last = bits.lastIndex(of: 1) else { return nil }
    bits.removeSubrange(last...)   // the closing 1 and its padding
    var at = 16, broken = false
    func u(_ n: Int) -> Int {
        guard at + n <= bits.count else { broken = true; return 0 }
        defer { at += n }
        return bits[at..<at + n].reduce(0) { $0 << 1 | Int($1) }
    }
    func ue() -> Int {
        var n = 0
        while !broken, u(1) == 0 { n += 1; if n > 31 { broken = true } }
        return broken ? 0 : (1 << n) - 1 + u(n)
    }
    _ = u(4)
    let layers = u(3)
    _ = u(1)
    // Profile and level
    at += 88 + 8
    if layers > 0 {
        let flags = (0..<layers).map { _ in (u(1), u(1)) }
        at += (8 - layers) * 2
        for (p, l) in flags { at += (p == 1 ? 88 : 0) + (l == 1 ? 8 : 0) }
    }
    _ = ue()
    if ue() == 3 { _ = u(1) }
    _ = ue(); _ = ue()
    if u(1) == 1 { for _ in 0..<4 { _ = ue() } }
    _ = ue(); _ = ue()
    let pocBits = ue() + 4
    for _ in (u(1) == 1 ? 0 : layers)...layers { _ = ue(); _ = ue(); _ = ue() }
    for _ in 0..<6 { _ = ue() }
    if u(1) == 1, u(1) == 1 { return nil }   // scaling lists
    _ = u(2)
    if u(1) == 1 { _ = u(8); _ = ue(); _ = ue(); _ = u(1) }
    let sets = ue()
    guard !broken, sets <= 64 else { return nil }
    var counts: [Int] = []
    for i in 0..<sets {
        if i > 0, u(1) == 1 {
            _ = u(1); _ = ue()
            var n = 0
            for _ in 0...counts[i - 1] { if u(1) == 1 { n += 1 } else if u(1) == 1 { n += 1 } }
            counts.append(n)
        } else {
            let n = ue() + ue()
            guard !broken, n <= 32 else { return nil }
            for _ in 0..<n { _ = ue(); _ = u(1) }
            counts.append(n)
        }
    }
    if u(1) == 1 { for _ in 0..<ue() where !broken { _ = u(pocBits); _ = u(1) } }
    _ = u(2)
    // Extra stream information (VUI)
    guard !broken, u(1) == 1 else { return nil }
    if u(1) == 1, u(8) == 255 { _ = u(32) }
    if u(1) == 1 { _ = u(1) }
    if u(1) == 1 { _ = u(4); if u(1) == 1 { _ = u(24) } }
    if u(1) == 1 { _ = ue(); _ = ue() }
    _ = u(3)
    if u(1) == 1 { for _ in 0..<4 { _ = ue() } }
    let flag = at
    guard u(1) == 0, !broken else { return nil }   // already there
    func be(_ v: UInt32) -> [UInt8] { (0..<32).map { UInt8(v >> (31 - UInt32($0)) & 1) } }
    // One tick lasts 1/fps second. Then: no tick count per picture, no buffer model.
    bits.replaceSubrange(flag...flag, with: [1] + be(1) + be(fps) + [0, 0])
    bits.append(1)
    while bits.count % 8 != 0 { bits.append(0) }
    var out = Data()
    zeros = 0
    for i in stride(from: 0, to: bits.count, by: 8) {
        let b = bits[i..<i + 8].reduce(0) { $0 << 1 | $1 }
        if zeros >= 2, b <= 3 { out.append(3); zeros = 0 }
        zeros = b == 0 ? zeros + 1 : 0
        out.append(b)
    }
    return out
}
