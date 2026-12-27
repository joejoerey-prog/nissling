import AppKit
import SwiftUI

// The floating chat panel beside Vexi. It takes typing without activating Vexi, so the
// app you were using keeps its place, and it closes on Esc or when it loses focus.
@MainActor
final class ChatPanelController: NSObject, NSWindowDelegate {
    static let size = CGSize(width: 320, height: 380)

    let session: ChatSession
    private let preferences: VexiPreferences
    private let panel: ChatPanel

    init(session: ChatSession, preferences: VexiPreferences) {
        self.session = session
        self.preferences = preferences
        panel = ChatPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: ChatView(session: session) { [weak self] in self?.close() })
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
    }

    var isOpen: Bool { panel.isVisible }

    func open(beside companionFrame: NSRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(companionFrame) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(ScreenBounds.chatOrigin(
                chatSize: Self.size, companionFrame: companionFrame, visible: visible,
                // Only the egg has a clear side margin; the dog and cat fill their panel.
                overlap: preferences.characterLook == .egg ? ScreenBounds.chatOverlap : 0
            ))
        }
        panel.makeKeyAndOrderFront(nil)
        session.isOpen = true
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        session.isOpen = false
    }

    func toggle(beside companionFrame: NSRect) {
        isOpen ? close() : open(beside: companionFrame)
    }

    // Clicking another app, or anywhere outside the panel, closes the chat.
    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}

// A borderless panel can't normally become key; this one must, to receive typing.
private final class ChatPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
