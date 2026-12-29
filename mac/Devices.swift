import Foundation
import Network

/// A TV or projector that has MacCast open.
struct Device: Hashable {
    let name: String, endpoint: NWEndpoint

    /// The one the person chose last. Remembered between launches, also while it is switched off.
    static var saved: String? {
        get { UserDefaults.standard.string(forKey: "device") }
        set { UserDefaults.standard.set(newValue, forKey: "device") }
    }

    /// Sorted by name, so the list does not jump around.
    static func list(_ found: Set<NWBrowser.Result>) -> [Device] {
        var byName: [String: Device] = [:]
        for r in found {
            if case .service(let name, _, _, _) = r.endpoint { byName[name] = Device(name: name, endpoint: r.endpoint) }
        }
        return byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The saved one if it is there, else the first.
    static func pick(_ all: [Device], saved: String?) -> Device? { all.first { $0.name == saved } ?? all.first }
}
