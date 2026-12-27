import Foundation
let turkish = Locale.preferredLanguages.first?.hasPrefix("tr") ?? false
func L(_ en: String, _ tr: String) -> String { turkish ? tr : en }
