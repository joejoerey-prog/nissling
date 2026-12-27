import AppKit
import SwiftUI

// Whether the eyes are mid-blink, Vexi's conversation mood, whether it is watching your
// work, whether its eyes are shut because an excluded app or window is in front, and
// whether chat replies go to a cloud model.
// The companion window drives them all; at rest the drawing is the approved static
// character.
@MainActor
@Observable
final class CharacterEyes {
    var isBlinking = false
    var mood: CharacterAnimator.Mood = .idle
    var isWatching = false
    var areShut = false
    // Shut because secure keyboard entry is on (Milestone 11b), not an excluded window.
    var isPasswordPaused = false
    var usesCloud = false
    // A short pulse of the eye badge each time Vexi reads the screen (Milestone 5c).
    var isReadingScreen = false
    // A red mic badge while Vexi is listening to the microphone (Milestone 9).
    var isListening = false
    // A cyan dot after a comment timed out unseen (Milestone 7d).
    var hasMissedComment = false
    // Milestone 21e: the name the user gave the companion, for VoiceOver.
    var companionName = CompanionName.defaultName
    // Milestone 3c: a quick orange flash with a jab, and whether mood colours fade
    // (not with Reduce Motion).
    var isFlashing = false
    var fadesColours = true
}

// A native interpretation of the approved reference, rather than its composited
// desktop screenshot: an egg-shaped glass body on two cartoon chicken legs. The only animated
// part drawn here is the blink; the idle bob moves the whole hosted view with Core
// Animation. Shapes and positions come from CharacterSilhouette, so clicks match.
struct VexiCharacterView: View {
    // The companion hosts the body, the mouth and each leg separately, so Core Animation
    // can wobble the body, move the mouth and swing each leg without redrawing anything.
    enum Part: Equatable {
        case all, body, mouth, leg(Int)
    }

    var eyes = CharacterEyes()
    var part: Part = .all

    var body: some View {
        ZStack {
            switch part {
            case .all:
                chickenLegs(CharacterSilhouette.legs)
                egg
                mouth
            case .body:
                egg
            case .mouth:
                mouth
            case .leg(let index):
                chickenLegs([CharacterSilhouette.legs[index]])
            }
        }
        .frame(width: 210, height: 210)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CharacterLook.egg.accessibilityLabel(name: eyes.companionName))
    }

    // The highlight, eyes, mouth, cheeks and badges, positioned as on the approved round
    // body and moved with the egg.
    @ViewBuilder
    private var face: some View {
        let eyeStyle = CharacterAnimator.eyeStyle(for: eyes.mood)
        ZStack {
            Ellipse()
                .fill(.white.opacity(0.24))
                .frame(width: 13, height: 48)
                .rotationEffect(.degrees(30))
                .blur(radius: 3)
                .offset(x: -44, y: -42)
            HStack(spacing: 42) {
                eye.rotationEffect(.degrees(7))
                eye.rotationEffect(.degrees(-7))
            }
            .scaleEffect(eyeStyle.scale)
            .scaleEffect(x: 1, y: eyes.isBlinking || eyes.areShut ? 0.1 : eyeStyle.openness)
            .animation(.easeInOut(duration: 0.05), value: eyes.isBlinking)
            .animation(.easeInOut(duration: 0.3), value: eyes.areShut)
            .offset(x: 10 + eyeStyle.offset.width, y: 9 + eyeStyle.offset.height)
            .animation(.easeInOut(duration: 0.25), value: eyes.mood)
            HStack(spacing: 83) {
                Circle().fill(CharacterTheme.cheek.color)
                Circle().fill(CharacterTheme.cheek.color)
            }
            .frame(width: 112, height: 14)
            .blur(radius: 4)
            .offset(x: 10, y: 34)
            if eyes.mood == .notification {
                // An unread reply: a small glowing dot on the upper right of the body.
                Circle()
                    .fill(.pink.opacity(0.85))
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: .pink, radius: 5)
                    .offset(x: 50, y: -52)
                    .transition(.opacity)
            }
            if eyes.hasMissedComment {
                // A missed comment: a small cyan dot at the top of the body; clicking
                // Vexi opens the chat with it.
                Circle()
                    .fill(.cyan.opacity(0.9))
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: .cyan, radius: 5)
                    .offset(x: 0, y: -68)
                    .transition(.opacity)
            }
            if eyes.isWatching {
                // Watching your work: a small eye badge on the upper left of the body.
                Image(systemName: "eye.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(.cyan.opacity(0.75)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.2))
                    .shadow(color: .cyan, radius: eyes.isReadingScreen ? 10 : 4)
                    .scaleEffect(eyes.isReadingScreen ? 1.45 : 1)
                    .animation(.easeInOut(duration: 0.25), value: eyes.isReadingScreen)
                    .offset(x: -48, y: -54)
                    .transition(.opacity)
            }
            if eyes.isListening {
                // Listening to the microphone: a red mic badge on the left of the body.
                Image(systemName: "mic.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(.red.opacity(0.85)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.2))
                    .shadow(color: .red, radius: 5)
                    .offset(x: -58, y: -24)
                    .transition(.opacity)
            }
            if eyes.usesCloud {
                // Chat replies go to a cloud model: a small cloud badge on the right of the body.
                Image(systemName: "cloud.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(.indigo.opacity(0.75)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.2))
                    .shadow(color: .indigo, radius: 4)
                    .offset(x: 56, y: -26)
                    .transition(.opacity)
            }
        }
    }

    // The smile on its own, where it sits on the face, so it can talk (Milestone 3b).
    private var mouth: some View {
        smile
            .offset(Self.mouthOffset)
            .offset(Self.viewOffset(CharacterSilhouette.body.centreOffset))
    }

    // The smile's centre from the face's centre, in SwiftUI points.
    static let mouthOffset = CGSize(width: 12, height: 37)
    static let mouthSize = CGSize(width: 18, height: 12)

    private var egg: some View {
        ZStack {
            glass(EggShape(topFraction: CharacterSilhouette.body.topFraction), size: CharacterSilhouette.body.size)
                .offset(Self.viewOffset(CharacterSilhouette.body.centreOffset))
            face.offset(Self.viewOffset(CharacterSilhouette.body.centreOffset))
        }
    }

    // Cartoon chicken legs in the same clear glass as the body, drawn behind it so the
    // tops of the shanks tuck under it.
    private func chickenLegs(_ legs: [[CharacterSilhouette.Segment]]) -> some View {
        ZStack {
            DesktopGlass().clipShape(ChickenLegsShape(legs: legs))
            ChickenLegsShape(legs: legs).fill(
                LinearGradient(colors: palette.legTint.map(\.color), startPoint: .top, endPoint: .bottom)
            )
            ChickenLegsShape(legs: legs).stroke(
                LinearGradient(colors: palette.rim.map(\.color), startPoint: .top, endPoint: .bottom),
                lineWidth: CharacterTheme.legRimWidth
            )
        }
        .animation(colourFade, value: palette)
        .frame(width: 210, height: 210)
    }

    // Milestone 3c: the colours for the current mood, faded unless Reduce Motion is on.
    private var palette: CharacterTheme.Palette {
        CharacterTheme.palette(for: eyes.mood, isFlashing: eyes.isFlashing)
    }

    private var colourFade: Animation? {
        eyes.fadesColours ? .easeInOut(duration: CharacterTheme.moodFade) : nil
    }

    // SwiftUI's y axis points down; CharacterSilhouette's points up.
    private static func viewOffset(_ offset: CGVector) -> CGSize {
        CGSize(width: offset.dx, height: -offset.dy)
    }

    private func glass<S: InsettableShape>(_ shape: S, size: CGSize) -> some View {
        ZStack {
            DesktopGlass().clipShape(shape)
            shape.fill(
                LinearGradient(colors: palette.bodyTint.map(\.color), startPoint: .top, endPoint: .bottom)
            )
            shape.strokeBorder(
                LinearGradient(colors: palette.rim.map(\.color), startPoint: .top, endPoint: .bottom),
                lineWidth: CharacterTheme.rimWidth
            )
            shape.strokeBorder(.white.opacity(0.14), lineWidth: 4).padding(3)
        }
        .animation(colourFade, value: palette)
        .frame(width: size.width, height: size.height)
    }

    private var eye: some View {
        ZStack(alignment: .topLeading) {
            Ellipse().fill(LinearGradient(colors: [.black, Color(red: 0.01, green: 0.04, blue: 0.12), .blue.opacity(0.8)], startPoint: .top, endPoint: .bottom))
            Ellipse().strokeBorder(.cyan.opacity(0.65), lineWidth: 0.8)
            Ellipse().fill(.white).frame(width: 7, height: 10).offset(x: 7, y: 6)
            Circle().fill(.white.opacity(0.4)).frame(width: 3).offset(x: 21, y: 11)
        }
        .frame(width: 29, height: 42)
    }

    private var smile: some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 0))
            path.addQuadCurve(to: CGPoint(x: 18, y: 0), control: CGPoint(x: 9, y: 17))
            path.addQuadCurve(to: CGPoint(x: 0, y: 0), control: CGPoint(x: 9, y: 6))
        }
        .fill(Color(red: 0.04, green: 0.02, blue: 0.08))
        .frame(width: Self.mouthSize.width, height: Self.mouthSize.height)
    }
}

// The outline of both chicken legs: every shank, spur and toe from CharacterSilhouette
// as a rounded stroke, merged into one shape so the glass rim runs around the outside.
struct ChickenLegsShape: Shape {
    var legs = CharacterSilhouette.legs

    func path(in rect: CGRect) -> Path {
        var outline = Path()
        for segment in legs.joined() {
            var line = Path()
            line.move(to: CGPoint(x: rect.midX + segment.from.dx, y: rect.midY - segment.from.dy))
            line.addLine(to: CGPoint(x: rect.midX + segment.to.dx, y: rect.midY - segment.to.dy))
            outline = outline.union(line.strokedPath(StrokeStyle(lineWidth: segment.width, lineCap: .round)))
        }
        return outline
    }
}

// Two half-ellipses of equal width meeting at the widest point, drawn with the usual
// four-arc Bézier approximation. Matches CharacterSilhouette.Egg.
struct EggShape: InsettableShape {
    var topFraction: CGFloat
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let k: CGFloat = 0.5523
        let radiusX = r.width / 2
        let top = r.height * topFraction
        let bottom = r.height - top
        let widest = r.minY + top
        var path = Path()
        path.move(to: CGPoint(x: r.midX, y: r.minY))
        path.addCurve(to: CGPoint(x: r.maxX, y: widest),
                      control1: CGPoint(x: r.midX + k * radiusX, y: r.minY),
                      control2: CGPoint(x: r.maxX, y: widest - k * top))
        path.addCurve(to: CGPoint(x: r.midX, y: r.maxY),
                      control1: CGPoint(x: r.maxX, y: widest + k * bottom),
                      control2: CGPoint(x: r.midX + k * radiusX, y: r.maxY))
        path.addCurve(to: CGPoint(x: r.minX, y: widest),
                      control1: CGPoint(x: r.midX - k * radiusX, y: r.maxY),
                      control2: CGPoint(x: r.minX, y: widest + k * bottom))
        path.addCurve(to: CGPoint(x: r.midX, y: r.minY),
                      control1: CGPoint(x: r.minX, y: widest - k * top),
                      control2: CGPoint(x: r.midX - k * radiusX, y: r.minY))
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> EggShape {
        var shape = self
        shape.insetAmount += amount
        return shape
    }
}

private struct DesktopGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        view.alphaValue = 0.32
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
