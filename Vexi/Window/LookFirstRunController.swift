import AppKit
import SwiftUI

// Milestone 21d: on a new install, a small panel asks which look Vexi should have. Closing
// it with the close button changes nothing: the egg stays and the panel shows again at the
// next launch.
@MainActor
final class LookFirstRunController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    var onChoose: (CharacterLook) -> Void = { _ in }
    var onClose: () -> Void = {}

    init(preferences: VexiPreferences) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 220),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Choose Nissling's look"
        window.setAccessibilityIdentifier("VexiLookFirstRun")
        window.isReleasedWhenClosed = false
        window.delegate = self
        let picker = LookPickerView(
            selected: preferences.characterLook, identifierPrefix: "VexiLookChoice",
            onChoose: { [weak self] look in
                preferences.chooseLook(look)
                self?.onChoose(look)
                self?.window.close()
            })
        // Critique fix 3: the intro wraps at the tiles' width, and the window takes its height from the content.
        let host = NSHostingController(rootView: VStack(spacing: 16) {
            Text("Pick how Nissling looks. You can change this later in Settings.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300)
            picker
        }.padding(20))
        host.sizingOptions = .preferredContentSize
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
    }

    func show() {
        window.level = .floating // An accessory app opens behind other apps' windows, so keep the panel in front.
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}
