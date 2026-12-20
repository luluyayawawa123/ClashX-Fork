import AppKit

final class AutoUpgardeManager: NSObject {
    static let shared = AutoUpgardeManager()

    func setupCheckForUpdatesMenuItem(_ item: NSMenuItem) {
        item.target = self
        item.action = #selector(openReleases)
    }

    @objc private func openReleases() {
        NSWorkspace.shared.open(URL(string: "https://github.com/luluyayawawa123/ClashX-Fork/releases/latest")!)
    }

    func addChannelMenuItem(_ button: NSPopUpButton) {
        button.removeAllItems()
        button.addItem(withTitle: "GitHub Releases")
        button.isEnabled = false
    }
}
