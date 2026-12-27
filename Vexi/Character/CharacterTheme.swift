import SwiftUI

// Milestone 3c: Vexi's colours, set once with no picker (decision V3). After reviewing
// Lagoon on 23 October 2026 you asked for green at the bottom fading to yellow in the top
// half, brighter cheeks and a stronger rim. The colours are plain RGBA values so they can
// be unit tested; the view turns them into SwiftUI colours. The eyes, mouth, highlight
// and badges keep their own colours.
enum CharacterTheme {
    struct RGBA: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double
        let alpha: Double

        func opacity(_ alpha: Double) -> RGBA { RGBA(red: red, green: green, blue: blue, alpha: alpha) }
        var color: Color { Color(red: red, green: green, blue: blue).opacity(alpha) }
    }

    static let white = RGBA(red: 1, green: 1, blue: 1, alpha: 1)
    static let yellow = RGBA(red: 1.00, green: 0.90, blue: 0.10, alpha: 1)
    static let green = RGBA(red: 0.15, green: 0.82, blue: 0.30, alpha: 1)
    static let coral = RGBA(red: 1.00, green: 0.42, blue: 0.38, alpha: 1)

    // The body's tint over the glass, top to bottom, in evenly spaced stops: yellow
    // through the top third, fading to green by the bottom third. About 45–50%: yellow
    // looked khaki over the grey glass any weaker. The blur still shows through.
    static let bodyTint = [yellow.opacity(0.50), yellow.opacity(0.48), green.opacity(0.45), green.opacity(0.48)]
    // The legs are below the body, so they're green.
    static let legTint = [green.opacity(0.45), green.opacity(0.48)]
    // The rim, top to bottom: brighter and thicker than before, so the shape stands out.
    static let rim = [white.opacity(0.95), yellow.opacity(0.95), green.opacity(0.95), white.opacity(0.85)]
    static let rimWidth: CGFloat = 2.2
    static let legRimWidth: CGFloat = 1.8
    static let cheek = coral.opacity(0.60)

    // Step 2: mood colours on the rim and the tint (there's no glow, decision V2). Each
    // palette keeps the same number of stops, so SwiftUI can fade between them.
    struct Palette: Equatable, Sendable {
        let bodyTint: [RGBA]
        let legTint: [RGBA]
        let rim: [RGBA]
    }

    static let red = RGBA(red: 0.95, green: 0.18, blue: 0.18, alpha: 1)
    static let deepRed = RGBA(red: 0.70, green: 0.05, blue: 0.12, alpha: 1)
    static let pink = RGBA(red: 1.00, green: 0.40, blue: 0.70, alpha: 1)
    static let indigo = RGBA(red: 0.32, green: 0.30, blue: 0.72, alpha: 1)
    static let orange = RGBA(red: 1.00, green: 0.55, blue: 0.08, alpha: 1)
    // How long the mood fade and the jab flash take.
    static let moodFade: TimeInterval = 0.4
    static let jabFlash: TimeInterval = 0.5

    static let normal = Palette(bodyTint: bodyTint, legTint: legTint, rim: rim)

    // Red while thinking (your choice, 23 October 2026), a pink rim while a reply waits,
    // dim indigo while sleepy, an orange flash with a jab, otherwise green to yellow.
    static func palette(for mood: CharacterAnimator.Mood, isFlashing: Bool = false) -> Palette {
        if isFlashing {
            return Palette(bodyTint: [orange.opacity(0.50), orange.opacity(0.48), orange.opacity(0.46), orange.opacity(0.48)],
                           legTint: [orange.opacity(0.45), orange.opacity(0.48)],
                           rim: [white.opacity(0.95), orange.opacity(0.95), orange.opacity(0.95), white.opacity(0.85)])
        }
        switch mood {
        case .thinking:
            return Palette(bodyTint: [red.opacity(0.48), red.opacity(0.46), deepRed.opacity(0.45), deepRed.opacity(0.48)],
                           legTint: [deepRed.opacity(0.45), deepRed.opacity(0.48)],
                           rim: [white.opacity(0.95), red.opacity(0.95), deepRed.opacity(0.95), white.opacity(0.85)])
        case .notification:
            return Palette(bodyTint: bodyTint, legTint: legTint,
                           rim: [white.opacity(0.95), pink.opacity(0.95), pink.opacity(0.95), white.opacity(0.85)])
        case .sleepy:
            return Palette(bodyTint: [indigo.opacity(0.42), indigo.opacity(0.40), indigo.opacity(0.40), indigo.opacity(0.44)],
                           legTint: [indigo.opacity(0.40), indigo.opacity(0.44)],
                           rim: [white.opacity(0.60), indigo.opacity(0.80), indigo.opacity(0.80), white.opacity(0.50)])
        case .idle, .listening:
            return normal
        }
    }

    // Step 2: the bubble's border and trail circles, yellow to green.
    static let bubbleBorder = [yellow.opacity(0.95), green.opacity(0.95)]
    static let bubbleBorderWidth: CGFloat = 1.6

    // Step 2: the shimmer, a soft white band across the glass now and then. Only while
    // motion is allowed and Vexi isn't sleepy.
    static let shimmerSweep: TimeInterval = 1.6
    static let shimmerCycle: TimeInterval = 20
    static let shimmerPeak = 0.40

    static func shimmers(mood: CharacterAnimator.Mood, motionAllowed: Bool) -> Bool {
        motionAllowed && mood != .sleepy
    }
}
