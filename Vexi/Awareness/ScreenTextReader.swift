import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

// What one read of the front window gives: its recognised lines and, only when a vision
// model will look at it (Milestone 5d), a shrunken JPEG of the window held in memory.
struct WindowCapture: Sendable {
    let lines: [String]
    let picture: Data?
    // Milestone 11e: QR code contents found in the window, only when asked for.
    var codes: [String] = []
}

// Milestone 5c: reads the words in an app's front window. The picture is taken with
// ScreenCaptureKit, read with Vision's on-device text recognition, and thrown away; only
// the recognised lines are returned, plus (5d) a small JPEG for the local vision model
// when asked. Nothing is saved, and nothing leaves the Mac.
@MainActor
protocol ScreenTextReader: AnyObject {
    func read(frontWindowOf pid: pid_t, wantsPicture: Bool, wantsCodes: Bool) async throws -> WindowCapture
}

enum ScreenTextError: Error, Equatable {
    case noWindow
    case captureFailed
    case timedOut
}

@MainActor
final class VisionScreenTextReader: ScreenTextReader {
    static let timeout: Duration = .seconds(8)

    // The longest side of the picture sent to the vision model, in pixels.
    static let pictureMaxSide = 1_280

    // OCR on a full Retina capture is slow; this keeps text readable at a smaller size.
    static let ocrMaxSide = 2_000

    func read(frontWindowOf pid: pid_t, wantsPicture: Bool, wantsCodes: Bool) async throws -> WindowCapture {
        let windowID = try Self.frontWindowID(of: pid)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID }),
              window.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier else {
            throw ScreenTextError.noWindow
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = max(1, Int(filter.contentRect.width * scale))
        configuration.height = max(1, Int(filter.contentRect.height * scale))
        configuration.showsCursor = false
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw ScreenTextError.captureFailed
        }
        let result = try await Self.withTimeout {
            try await Self.recognise(ScreenText.scaled(image, maxSide: Self.ocrMaxSide) ?? image, wantsCodes: wantsCodes)
        }
        return WindowCapture(lines: result.lines, picture: wantsPicture ? Self.jpeg(image, maxSide: Self.pictureMaxSide) : nil,
                             codes: result.codes)
    }

    // Shrinks the capture and encodes it as JPEG in memory; it is never written to disk.
    nonisolated static func jpeg(_ image: CGImage, maxSide: Int) -> Data? {
        guard let shrunk = ScreenText.scaled(image, maxSide: maxSide) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, shrunk, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // The app's front window by the shared rule, skipping tiny helper windows.
    static func frontWindowID(of pid: pid_t) throws -> CGWindowID {
        // A timed-out window list (5f) counts as a failed capture, not a missing window.
        guard let windows = FrontWindow.onScreen(timeout: FrontWindow.timeout) else { throw ScreenTextError.captureFailed }
        guard let window = FrontWindow.pick(from: windows, pid: pid),
              let id = window[kCGWindowNumber as String] as? CGWindowID else {
            throw ScreenTextError.noWindow
        }
        return id
    }

    // On-device recognition, away from the main thread. Lines come back top to bottom,
    // then left to right. With wantsCodes, QR codes are found in the same pass (11e).
    nonisolated static func recognise(_ image: CGImage, wantsCodes: Bool = false) async throws -> (lines: [String], codes: [String]) {
        try await Task.detached(priority: .utility) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["en-GB", "en-US"]
            let barcodes = VNDetectBarcodesRequest()
            barcodes.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: image).perform(wantsCodes ? [request, barcodes] : [request])
            let observations = request.results ?? []
            let ordered = observations.sorted { first, second in
                let a = first.boundingBox, b = second.boundingBox
                if abs(a.midY - b.midY) > 0.01 { return a.midY > b.midY }
                return a.minX < b.minX
            }
            let lines = ordered.compactMap { $0.topCandidates(1).first?.string }
            let found = (barcodes.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                .compactMap(\.payloadStringValue).filter { !$0.isEmpty }
            var codes: [String] = []
            for code in found where !codes.contains(code) { codes.append(code) }
            return (lines, wantsCodes ? codes : [])
        }.value
    }

    nonisolated static func withTimeout<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ScreenTextError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ScreenTextError.timedOut }
            return first
        }
    }
}

// For UI tests: canned text for the scripted apps, including a password line the secret
// filter must drop, and a stand-in picture. No capture or recognition happens.
@MainActor
final class FakeScreenTextReader: ScreenTextReader {
    static let launchArgument = "--vexi-fake-screen-text"
    static let lines = [
        "func greet() -> String {",
        "    return \"Hello from the fake screen\"",
        "Password: hunter2-fake",
        "}",
    ]

    static let picture = Data("fake-picture".utf8)
    static let codes = ["https://example.com/vexi-fake-qr"]

    func read(frontWindowOf pid: pid_t, wantsPicture: Bool, wantsCodes: Bool) async throws -> WindowCapture {
        try? await Task.sleep(for: .milliseconds(200))
        return WindowCapture(lines: Self.lines, picture: wantsPicture ? Self.picture : nil,
                             codes: wantsCodes ? Self.codes : [])
    }
}
