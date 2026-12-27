import AppKit
import SwiftUI

// On a new install, after the look choice: says whether Ollama and a model are ready.
// Shown once on first run, and again from Get Started… in the menu; nothing is downloaded and the only request is the local model list.
@MainActor
final class SetupGuideController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    var onClose: () -> Void = {}
    // "Start chatting", shown once Ollama and a model are ready. Set by the app delegate.
    var onStartChat: () -> Void = {}

    init(client: any ModelClient) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Get started"
        window.setAccessibilityIdentifier("VexiSetupGuide")
        window.isReleasedWhenClosed = false
        window.delegate = self
        let host = NSHostingController(rootView: SetupGuideView(client: client) { [weak self] in
            self?.window.close()
            self?.onStartChat()
        })
        host.sizingOptions = .preferredContentSize // The window shrinks when the steps collapse.
        window.contentViewController = host
    }

    func show() {
        window.level = .floating // An accessory app opens behind other apps' windows, so keep the panel in front.
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}

private struct SetupGuideView: View {
    let client: any ModelClient
    let startChat: () -> Void
    @State private var status = "Checking…"
    @State private var isReady = false

    private static let command = "ollama pull \(ModelClientError.suggestedModel)"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("To chat, Nissling needs two free things on your Mac: the Ollama app and an AI model (the “brain” that writes the replies).")
            if isReady {
                Label(status, systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .symbolRenderingMode(.multicolor)
                    .accessibilityIdentifier("VexiSetupStatus")
                Button("Start chatting", action: startChat)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("VexiSetupStartChat")
            } else {
                Text(status).font(.headline).accessibilityIdentifier("VexiSetupStatus")
                steps
            }
            Text("Optional: Nissling can remember things in a folder you choose. Set this later in Settings → Memory.")
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 380, alignment: .leading)
        .padding(20)
        .task { await check() }
    }

    // Shown until Ollama and a model are ready.
    @ViewBuilder private var steps: some View {
        Text("Step 1. Download Ollama, install it, then open it.")
        Button("Get Ollama") { NSWorkspace.shared.open(URL(string: "https://ollama.com/download")!) }
        Text("Step 2. Click Copy. Open the Terminal app, paste, then press Return. Wait until it finishes.")
        HStack {
            Text(Self.command).font(.body.monospaced()).textSelection(.enabled)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Self.command, forType: .string)
            }
        }
        Text("Step 3. Click Check again.")
        Button("Check again") { Task { await check() } }
    }

    private func check() async {
        status = "Checking…"
        isReady = false
        do {
            isReady = try await !client.installedModels().isEmpty
            status = isReady ? "Ready. You can chat now." : "Ollama is open, but it has no model yet. Do step 2."
        } catch {
            let failure = OllamaClient.map(error) as? ModelClientError
            status = failure == .notRunning ? "Ollama is not open yet. Do step 1."
                : failure?.userMessage ?? error.localizedDescription
        }
    }
}
