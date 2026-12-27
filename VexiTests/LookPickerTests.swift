import Foundation
import Testing

// Milestone 21d: the picker shows the looks in a fixed order with unique identifiers, and
// the egg is the one look with no pack (its preview uses the egg view).
@MainActor
struct LookPickerTests {
    @Test func testTileOrderIsEggDachshundCat() {
        #expect(LookPickerView.tileLooks == [.egg, .dachshund, .cat])
    }

    @Test func testIdentifiersAreUniqueAndUseThePrefix() {
        let ids = LookPickerView.tileLooks.map { LookPickerView.identifier(prefix: "P", look: $0) }
        #expect(Set(ids).count == ids.count)
        #expect(ids == ["P-egg", "P-dachshund", "P-cat"])
    }

    @Test func testOnlyTheEggHasNoPack() {
        #expect(CharacterPack.pack(for: .egg) == nil)
        #expect(CharacterPack.pack(for: .dachshund) != nil)
        #expect(CharacterPack.pack(for: .cat) != nil)
    }
}
