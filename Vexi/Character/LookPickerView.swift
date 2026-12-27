import SwiftUI

// Milestone 21d: three tiles, one per look, shared by Settings and the first-run panel.
// Each preview is drawn from the real art with a fresh CharacterEyes, so it is still and
// carries none of the companion's live badges.
struct LookPickerView: View {
    let selected: CharacterLook
    let identifierPrefix: String
    let onChoose: (CharacterLook) -> Void
    @FocusState private var focused: CharacterLook?

    static let tileLooks = CharacterLook.allCases
    static let previewSize: CGFloat = 72

    static func identifier(prefix: String, look: CharacterLook) -> String {
        "\(prefix)-\(look.rawValue)"
    }

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Self.tileLooks, id: \.self) { look in
                tile(look)
            }
        }
    }

    private func tile(_ look: CharacterLook) -> some View {
        let isSelected = look == selected
        return Button { onChoose(look) } label: {
            VStack(spacing: 6) {
                preview(look)
                    .frame(width: 210, height: 210)
                    .scaleEffect(Self.previewSize / 210)
                    .frame(width: Self.previewSize, height: Self.previewSize)
                    .accessibilityHidden(true)
                Text(look.displayName).font(.callout)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.3),
                              lineWidth: isSelected ? 2 : 1))
            // Keyboard focus: a thin dashed grey outline, so it never reads as the selection.
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .padding(3)
                .opacity(focused == look ? 1 : 0))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focused($focused, equals: look)
        .accessibilityLabel(look.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(Self.identifier(prefix: identifierPrefix, look: look))
    }

    @ViewBuilder
    private func preview(_ look: CharacterLook) -> some View {
        if let pack = CharacterPack.pack(for: look) {
            PackCharacterView(pack: pack, fixedTime: 0)
        } else {
            VexiCharacterView(eyes: CharacterEyes(), part: .all)
        }
    }
}
