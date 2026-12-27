import CryptoKit
import Foundation
import Network

func nowUs() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000) }

extension Data {
    mutating func be<T: FixedWidthInteger>(_ v: T) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    func beInt64(_ at: Int) -> Int64 {
        var v: Int64 = 0
        for i in 0..<8 { v = v << 8 | Int64(self[startIndex + at + i]) }
        return v
    }
}

/// Encrypted TCP link to the TV. All calls happen on `queue`.
final class Link {
    static var serviceClass = NWParameters.ServiceClass.interactiveVideo
    let queue: DispatchQueue
    var onReady: () -> Void = {}
    var onWaiting: () -> Void = {}
    var onMessage: (UInt8, Int64, Int64) -> Void = { _, _, _ in }
    var onClose: (String) -> Void = { _ in }
    private var conn: NWConnection
    private let endpoint: NWEndpoint
    private var attempts = 0
    private let psk: Data
    private var txKey: SymmetricKey?, rxKey: SymmetricKey?
    private var txCount: UInt64 = 0, rxCount: UInt64 = 0
    private var closed = false

    init(_ endpoint: NWEndpoint, psk: Data, queue: DispatchQueue) {
        self.queue = queue
        self.psk = psk
        self.endpoint = endpoint
        conn = Self.connection(endpoint)
    }

    private static func connection(_ endpoint: NWEndpoint) -> NWConnection {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let p = NWParameters(tls: nil, tcp: tcp)
        p.serviceClass = Link.serviceClass
        return NWConnection(to: endpoint, using: p)
    }

    func start() {
        attempts += 1
        let c = conn
        // Right after an update, macOS can leave the first connection hanging. A new one works.
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.closed, self.conn === c, c.state == .preparing else { return }
            if self.attempts >= 5 { return self.close(L("Cannot reach the TV.", "TV'ye ulaşılamıyor.")) }
            c.stateUpdateHandler = nil
            c.cancel()
            self.conn = Self.connection(self.endpoint)
            self.start()
        }
        conn.stateUpdateHandler = { [weak self] s in
            switch s {
            case .ready: self?.handshake()
            case .failed(let e): self?.close("\(L("Connection failed", "Bağlantı kurulamadı")): \(e.localizedDescription)")
            case .waiting(let e):
                // macOS reports this while its Local Network question is still open, so give the person time to answer.
                guard let self else { return }
                if self.conn.currentPath?.unsatisfiedReason == .localNetworkDenied {
                    self.onWaiting()
                    self.queue.asyncAfter(deadline: .now() + 30) { if self.txKey == nil { self.close(L("Allow MacCast under Privacy & Security > Local Network.", "Gizlilik ve Güvenlik > Yerel Ağ bölümünde MacCast'e izin ver.")) } }
                } else { self.close("\(L("Cannot reach the TV", "TV'ye ulaşılamıyor")): \(e.localizedDescription)") }
            default: break
            }
        }
        conn.start(queue: queue)
    }

    func close(_ why: String) {
        if closed { return }
        closed = true
        conn.cancel()
        onClose(why)
    }

    private func handshake() {
        let nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        conn.send(content: Data("MCS1".utf8) + nonce, completion: .idempotent)
        conn.receive(minimumIncompleteLength: 16, maximumLength: 16) { [weak self] d, _, _, _ in
            guard let self else { return }
            guard let d, d.count == 16 else { return self.close(L("The TV closed the connection.", "TV bağlantıyı kapattı.")) }
            func key(_ label: String) -> SymmetricKey {
                SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: d + nonce + Data(label.utf8), using: SymmetricKey(data: self.psk)))
            }
            self.txKey = key("c2s")
            self.rxKey = key("s2c")
            self.onReady()
            self.readNext()
        }
    }

    private func iv(_ n: UInt64) -> AES.GCM.Nonce {
        var d = Data(count: 4)
        d.be(n)
        return try! AES.GCM.Nonce(data: d)
    }

    func send(_ type: UInt8, _ body: Data) {
        guard let k = txKey, !closed else { return }
        var plain = Data([type])
        plain.append(body)
        let box = try! AES.GCM.seal(plain, using: k, nonce: iv(txCount))
        txCount += 1
        var out = Data(capacity: plain.count + 20)
        out.be(UInt32(box.ciphertext.count + 16))
        out.append(box.ciphertext)
        out.append(box.tag)
        conn.send(content: out, completion: .contentProcessed { [weak self] e in
            if let e { self?.close("\(L("Connection lost", "Bağlantı koptu")): \(e.localizedDescription)") }
        })
    }

    private func readNext() {
        // Every message from the TV is 4 + 17 + 16 bytes.
        conn.receive(minimumIncompleteLength: 37, maximumLength: 37) { [weak self] d, _, _, _ in
            guard let self, !self.closed else { return }
            guard let d, d.count == 37, let k = self.rxKey,
                  let box = try? AES.GCM.SealedBox(nonce: self.iv(self.rxCount), ciphertext: d[4..<21], tag: d[21..<37]),
                  let p = try? AES.GCM.open(box, using: k) else { return self.close(L("MacCast was closed on the TV.", "TV'de MacCast kapatıldı.")) }
            self.rxCount += 1
            self.onMessage(p[p.startIndex], p.beInt64(1), p.beInt64(9))
            self.readNext()
        }
    }
}
