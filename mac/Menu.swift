import AppKit

/// The menus at the top of the screen.
final class Menus: NSObject, NSMenuItemValidation {
    private let model: Model
    init(_ m: Model) { model = m }

    func install() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let i = NSMenuItem(), m = NSMenu(title: title)
            i.submenu = m
            bar.addItem(i)
            return m
        }
        let app = menu("MacCast")
        app.addItem(withTitle: L("About MacCast", "MacCast Hakkında"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: L("Hide MacCast", "MacCast'i Gizle"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: L("Hide Others", "Diğerlerini Gizle"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: L("Show All", "Tümünü Göster"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: L("Quit MacCast", "MacCast'ten Çık"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let cast = menu(L("Cast", "Yansıtma"))
        cast.addItem(withTitle: L("Start", "Başlat"), action: #selector(toggle), keyEquivalent: "r").target = self
        cast.addItem(.separator())
        cast.addItem(withTitle: L("Film Mode", "Film Modu"), action: #selector(film), keyEquivalent: "").target = self
        cast.addItem(withTitle: L("Motion Test on TV", "TV'de Hareket Testi"), action: #selector(test), keyEquivalent: "").target = self
        cast.addItem(.separator())
        cast.addItem(withTitle: L("Show Log in Finder", "Kaydı Finder'da Göster"), action: #selector(showLog), keyEquivalent: "").target = self

        let window = menu(L("Window", "Pencere"))
        window.addItem(withTitle: L("Minimize", "Küçült"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: L("Close", "Kapat"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = bar
        NSApp.windowsMenu = window
    }

    @objc private func film() { model.quality.film.toggle() }
    @objc private func test() { model.motionTest() }
    @objc private func toggle() { model.press() }
    @objc private func showLog() { NSWorkspace.shared.activateFileViewerSelecting([SessionLog.url]) }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(toggle) {
            i.title = model.active ? L("Stop", "Durdur") : L("Start", "Başlat")
            return model.phase != .searching && model.phase != .permission
        }
        if i.action == #selector(film) { i.state = model.quality.film ? .on : .off; return model.phase != .connecting }
        if i.action == #selector(test) { return model.phase == .ready }
        if i.action == #selector(showLog) { return FileManager.default.fileExists(atPath: SessionLog.url.path) }
        return true
    }
}
