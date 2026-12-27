import SwiftUI

// Milestone 21a: draws a pack look (the dachshund) in the companion's 210-point layout
// square, from the pack's flat layers. It shows the same privacy and status badges as the
// egg, from the same CharacterEyes state, because monitoring must be visible while it is
// active (AGENTS.md).
//
// Milestone 21b: the layers move (PackMotion), the art flips to face the way the dog
// walks, and the moods show as cues. Only the art flips: the badges and the mood cues
// are drawn on top, unflipped, so they stay readable.
struct PackCharacterView: View {
    let pack: CharacterPack
    var eyes = CharacterEyes()
    var motion = PackMotionState()
    // For pictures: draw this moment instead of following the clock.
    var fixedTime: TimeInterval?
    private let layout: CharacterPackLayout

    init(pack: CharacterPack, eyes: CharacterEyes = CharacterEyes(),
         motion: PackMotionState = PackMotionState(), fixedTime: TimeInterval? = nil) {
        self.pack = pack
        self.eyes = eyes
        self.motion = motion
        self.fixedTime = fixedTime
        layout = CharacterPackLayout(pack: pack)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: fixedTime != nil || !motion.allowsMotion)) { context in
            content(at: fixedTime ?? context.date.timeIntervalSinceReferenceDate)
        }
        .frame(width: CharacterPackLayout.viewSize, height: CharacterPackLayout.viewSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pack.look.accessibilityLabel(name: eyes.companionName))
    }

    private func content(at time: TimeInterval) -> some View {
        let poses = PackMotion.poses(for: pack, input: PackMotion.Input(
            time: time, allowsMotion: motion.allowsMotion, stepPeriod: motion.stepPeriod,
            stepOrigin: motion.stepOrigin, wagStartedAt: motion.wagStartedAt, mood: eyes.mood,
            seed: motion.seed))
        let head = headRect
        return ZStack {
            ZStack {
                ForEach(pack.layers, id: \.id) { layer in
                    layerView(layer, poses: poses, time: time)
                }
            }
            // Facing away from the drawing's native facing mirrors the art about the middle of the square.
            .scaleEffect(x: mirrored ? -1 : 1, y: 1, anchor: .center)
            moodCues(head: head, time: time)
            badges(head: head)
        }
    }

    private var mirrored: Bool { PackMotion.isMirrored(facing: motion.facing, native: pack.nativeFacing) }

    // The head in view coordinates (y down), mirrored when the art is flipped, so the
    // cues and badges follow the head without being flipped themselves.
    private var headRect: CGRect {
        let head = layout.viewBounds(of: "head") ?? CGRect(x: 80, y: 40, width: 100, height: 80)
        guard mirrored else { return head }
        return CGRect(x: CharacterPackLayout.viewSize - head.maxX, y: head.minY, width: head.width, height: head.height)
    }

    // MARK: Layers

    @ViewBuilder
    private func layerView(_ layer: CharacterPack.Layer, poses: [String: PackMotion.Pose], time: TimeInterval) -> some View {
        if let cgPath = layout.viewPath(for: layer) {
            let path = Path(cgPath)
            let size = CharacterPackLayout.viewSize
            let closeAnchor = layout.closeAnchor(for: layer)
            let closed = pack.eyeLayers.contains(layer.id) && (eyes.isBlinking || eyes.areShut || eyes.mood == .sleepy)
            ZStack {
                if let fill = layer.fill, let colour = Color(hex: fill) {
                    path.fill(colour)
                }
                if let stroke = layer.stroke {
                    path.stroke(outlineColour(stroke, time: time),
                                style: StrokeStyle(lineWidth: layer.strokeWidth * layout.scale,
                                                   lineCap: .round, lineJoin: .round))
                }
            }
            .transformEffect(layout.ownTransform(for: layer, poses: poses))
            .offset(layout.ownOffset(for: layer, poses: poses))
            .scaleEffect(x: 1, y: closed ? 0.1 : 1, anchor: UnitPoint(x: closeAnchor.x / size, y: closeAnchor.y / size))
            .transformEffect(layout.ancestorTransform(for: layer, poses: poses))
            .animation(.easeInOut(duration: 0.05), value: eyes.isBlinking)
            .animation(.easeInOut(duration: 0.3), value: eyes.areShut)
        }
    }

    // The outline: ink normally, orange for the moment of a jab, and a pink pulse while a
    // reply is waiting (held steady when motion is off).
    private func outlineColour(_ hex: String, time: TimeInterval) -> Color {
        if eyes.isFlashing { return CharacterTheme.orange.color }
        guard eyes.mood == .notification, let base = Color.components(hex: hex) else {
            return Color(hex: hex) ?? .black
        }
        let pulse = motion.allowsMotion ? 0.5 + 0.5 * sin(2 * .pi * time / PackCharacterView.pulsePeriod) : 0.75
        let pink = CharacterTheme.pink
        return Color(red: base.red + (pink.red - base.red) * pulse,
                     green: base.green + (pink.green - base.green) * pulse,
                     blue: base.blue + (pink.blue - base.blue) * pulse)
    }

    static let pulsePeriod: TimeInterval = 1.2

    // MARK: Mood cues

    // Three small thought dots drifting up and away from the head while thinking.
    @ViewBuilder
    private func moodCues(head: CGRect, time: TimeInterval) -> some View {
        if eyes.mood == .thinking {
            let direction: CGFloat = motion.facing == .left ? -1 : 1
            // Above the front half of the head, so the three dots stay inside the square.
            let start = CGPoint(x: head.midX + direction * 8, y: head.minY - 2)
            ZStack {
                ForEach(0..<3, id: \.self) { index in
                    let size = CGFloat(4 + index * 2)
                    let glow = motion.allowsMotion ? max(0.25, sin(2 * .pi * (time * 0.8 - Double(index) * 0.2)) * 0.5 + 0.5) : 0.9
                    Circle()
                        .fill(.white.opacity(0.95))
                        .overlay(Circle().strokeBorder(Color(hex: "#111111") ?? .black, lineWidth: 1.2))
                        .frame(width: size, height: size)
                        .opacity(glow)
                        .position(x: start.x + direction * CGFloat(index * 10),
                                  y: max(start.y - CGFloat(4 + index * 8), 8))
                }
            }
        }
    }

    // MARK: Badges

    // The badges sit above the head, in the same colours and sizes as on the egg.
    @ViewBuilder
    private func badges(head: CGRect) -> some View {
        let row = max(head.minY - 12, 12)
        ZStack {
            if eyes.mood == .notification {
                Circle()
                    .fill(.pink.opacity(0.85))
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: .pink, radius: 5)
                    .position(x: head.maxX - 10, y: head.minY + 6)
            }
            if eyes.hasMissedComment {
                Circle()
                    .fill(.cyan.opacity(0.9))
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: .cyan, radius: 5)
                    .position(x: head.minX + 76, y: row)
            }
            if eyes.isWatching {
                badge("eye.fill", size: 10, colour: .cyan.opacity(0.75), glow: .cyan,
                      radius: eyes.isReadingScreen ? 10 : 4)
                    .scaleEffect(eyes.isReadingScreen ? 1.45 : 1)
                    .animation(.easeInOut(duration: 0.25), value: eyes.isReadingScreen)
                    .position(x: head.minX + 6, y: row)
            }
            if eyes.isListening {
                badge("mic.fill", size: 10, colour: .red.opacity(0.85), glow: .red, radius: 5)
                    .position(x: head.minX + 30, y: row)
            }
            if eyes.usesCloud {
                badge("cloud.fill", size: 9, colour: .indigo.opacity(0.75), glow: .indigo, radius: 4)
                    .position(x: head.minX + 54, y: row)
            }
        }
    }

    private func badge(_ symbol: String, size: CGFloat, colour: Color, glow: Color, radius: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(colour))
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.2))
            .shadow(color: glow, radius: radius)
    }
}

extension Color {
    // "#RRGGBB" or "#RGB" as 0...1 components; nil for anything else.
    static func components(hex: String) -> (red: Double, green: Double, blue: Double)? {
        var text = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    init?(hex: String) {
        guard let parts = Color.components(hex: hex) else { return nil }
        self.init(red: parts.red, green: parts.green, blue: parts.blue)
    }
}
