import CoreGraphics

// Milestone 21a: a companion look drawn from flat SVG-style layers, in the order they are
// painted. Colours are hex text and shapes are path text, so the data is Sendable and can
// be compared with the reference art in `samples/` by a unit test. The egg is not a
// pack: it keeps its own drawing code.
struct CharacterPack: Sendable, Equatable {
    // Milestone 21b: one motion of a layer, from the reference art's `data-anim` text, such
    // as "wag rotate -12..12 500ms". `rotate` is in degrees about the layer's pivot and
    // `scaleY` is a scale about it. `intervalMs` is for a motion that repeats with a gap
    // (the blink); the window controller runs the real blink, so PackMotion ignores it.
    struct Motion: Sendable, Equatable {
        // `flap` is the reference art's fixed-period word. `drift` (21c) is a gentle random
        // turn with no period: see PackMotion.drift. `periodMs` is 0 for it.
        enum Kind: String, Sendable { case wag, sway, nod, tilt, flap, breathe, blink, drift }
        enum Property: String, Sendable { case rotate, scaleY }

        let kind: Kind
        let property: Property
        let from: Double
        let to: Double
        let periodMs: Double
        let intervalMs: Double?
    }

    struct Layer: Sendable, Equatable {
        enum Shape: Sendable, Equatable {
            case path(String)
            case ellipse(cx: Double, cy: Double, rx: Double, ry: Double)
        }

        let id: String
        let shape: Shape
        // Hex colours such as "#A65D2E"; nil means none.
        let fill: String?
        let stroke: String?
        let strokeWidth: Double
        // Degrees, about the centre of an ellipse. Paths are not rotated.
        let rotation: Double
        // Where the layer turns or scales from, in pack coordinates (21b).
        var pivot: CGPoint? = nil
        var motions: [Motion] = []
        // Milestone 21c: the id of the layer this one is grouped under. It takes that layer's
        // pose about that layer's pivot, after its own (chains are allowed).
        var parent: String? = nil
    }

    let look: CharacterLook
    let name: String
    // The size of the reference canvas the layer coordinates belong to (y points down).
    let canvas: CGSize
    let layers: [Layer]
    // Milestone 21c: what used to be hard-coded for the dachshund, so a second pack can
    // share the code. The diagonal trot pairs swing against each other, the eye layers
    // are the shapes that close for a blink, sleep or shut eyes, and the thinking layers
    // look up by `thinkingLook` (pack units, y down). `nativeFacing` is the way the
    // drawing faces as made: it is mirrored when the walk faces the other way.
    var trotA: [String] = []
    var trotB: [String] = []
    var eyeLayers: [String] = []
    var thinkingLayers: [String] = []
    var thinkingLook: CGSize = .zero
    var nativeFacing: PackMotion.Facing = .right

    // The brown dachshund, from samples/dachshund_brown.svg.
    static let dachshund = CharacterPack(
        look: .dachshund,
        name: "dachshund_brown",
        canvas: CGSize(width: 1081, height: 991),
        layers: [
            Layer(id: "tail", shape: .path("M190 560 C130 520 95 440 108 372 C116 335 148 322 168 336 C176 346 168 360 158 372 C154 420 176 480 218 528 Z"),
                  fill: "#A65D2E", stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 190, y: 530), motions: [
                      Motion(kind: .wag, property: .rotate, from: -12, to: 12, periodMs: 500, intervalMs: nil),
                      Motion(kind: .sway, property: .rotate, from: -12, to: 12, periodMs: 1600, intervalMs: nil),
                  ]),
            Layer(id: "leg-back-far", shape: .path("M300 720 H380 L374 790 C392 802 420 814 422 848 C416 876 350 884 322 870 C298 856 294 790 300 720Z"),
                  fill: "#7F401F", stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 340, y: 720), motions: []),
            Layer(id: "leg-front-far", shape: .path("M780 730 H850 L846 792 C868 804 892 818 894 846 C888 872 820 880 792 868 C770 854 768 790 780 730Z"),
                  fill: "#7F401F", stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 815, y: 730), motions: []),
            Layer(id: "leg-back-near", shape: .path("M195 700 H262 L252 790 C266 800 292 812 294 850 C292 884 232 892 200 880 C174 868 176 800 195 700Z"),
                  fill: "#A65D2E", stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 205, y: 710), motions: []),
            Layer(id: "leg-front-near", shape: .path("M690 740 H772 L766 800 C790 812 820 826 822 858 C816 892 740 902 706 890 C682 876 678 800 690 740Z"),
                  fill: "#A65D2E", stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 730, y: 745), motions: []),
            Layer(id: "body", shape: .path("M170 600 C170 520 250 495 330 498 L760 505 C850 510 880 580 860 650 C845 715 790 745 730 748 L330 752 C230 755 170 700 170 600 Z"),
                  fill: "#A65D2E", stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 500, y: 620), motions: [
                      Motion(kind: .breathe, property: .scaleY, from: 1, to: 1.02, periodMs: 2400, intervalMs: nil),
                  ]),
            Layer(id: "collar", shape: .path("M640 500 L842 520 L848 575 C778 585 708 568 662 540 Z"),
                  fill: "#B8471F", stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 740, y: 520), motions: []),
            Layer(id: "collar-tag", shape: .ellipse(cx: 768, cy: 598, rx: 16, ry: 16),
                  fill: "#F6C343", stroke: "#111111", strokeWidth: 10, rotation: 0,
                  pivot: nil, motions: []),
            Layer(id: "head", shape: .path("M525 380 C535 270 640 208 758 200 C848 202 900 252 906 310 C940 316 985 322 1015 336 C1042 350 1038 396 1004 418 C962 446 890 470 826 458 C812 520 776 542 700 524 C610 502 520 450 525 380 Z"),
                  fill: "#A65D2E", stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 720, y: 500), motions: [
                      Motion(kind: .nod, property: .rotate, from: -4, to: 4, periodMs: 1800, intervalMs: nil),
                  ]),
            Layer(id: "ear", shape: .path("M672 250 C596 226 520 292 512 384 C512 452 574 520 640 516 C684 514 698 488 696 456 L688 254 Z"),
                  fill: "#7F401F", stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 672, y: 252), motions: [
                      Motion(kind: .drift, property: .rotate, from: -6, to: 6, periodMs: 0, intervalMs: nil),
                  ]),
            Layer(id: "eye", shape: .ellipse(cx: 772, cy: 320, rx: 18, ry: 26),
                  fill: "#111111", stroke: nil, strokeWidth: 13, rotation: 0,
                  pivot: CGPoint(x: 772, y: 320), motions: [
                      Motion(kind: .blink, property: .scaleY, from: 1, to: 0.1, periodMs: 150, intervalMs: 4000),
                  ]),
            Layer(id: "eye-highlight", shape: .ellipse(cx: 779, cy: 309, rx: 6, ry: 6),
                  fill: "#FFFFFF", stroke: nil, strokeWidth: 13, rotation: 0,
                  pivot: nil, motions: []),
            Layer(id: "eye-far", shape: .ellipse(cx: 868, cy: 300, rx: 12, ry: 17),
                  fill: "#111111", stroke: nil, strokeWidth: 13, rotation: 0,
                  pivot: nil, motions: []),
            Layer(id: "nose", shape: .ellipse(cx: 992, cy: 372, rx: 38, ry: 30),
                  fill: "#111111", stroke: nil, strokeWidth: 13, rotation: -15,
                  pivot: nil, motions: []),
            Layer(id: "mouth", shape: .path("M795 430 C832 460 902 464 962 424"),
                  fill: nil, stroke: "#111111", strokeWidth: 13, rotation: 0,
                  pivot: nil, motions: [])
        ],
        trotA: ["leg-front-near", "leg-back-far"],
        trotB: ["leg-front-far", "leg-back-near"],
        eyeLayers: ["eye", "eye-highlight", "eye-far"],
        thinkingLayers: ["eye", "eye-highlight", "eye-far"],
        thinkingLook: CGSize(width: 0, height: -26),
        nativeFacing: .right
    )

    // The black and white tuxedo cat, from samples/cat_tuxedo.svg. The art sits in a group
    // with a uniform scale and a shift; the layout's fit-to-width removes both, so the
    // coordinates here are the SVG's own. The ears' "twitch" is the random drift, and the
    // tail has a quick wag the SVG does not have (the click and reply wag).
    static let cat = CharacterPack(
        look: .cat,
        name: "cat_tuxedo",
        canvas: CGSize(width: 940, height: 885),
        layers: [
            Layer(id: "tail", shape: .path("M770 520 C830 500 860 430 850 350 C842 290 800 250 756 262 C732 270 734 304 756 312 C780 322 792 352 780 400 C770 440 740 468 700 474 Z"),
                  fill: "#2B2B2B", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 770, y: 490),
                  motions: [
                      Motion(kind: .sway, property: .rotate, from: -8, to: 8, periodMs: 1400, intervalMs: nil),
                      Motion(kind: .wag, property: .rotate, from: -12, to: 12, periodMs: 450, intervalMs: nil),
                  ]),
            Layer(id: "leg-back-far", shape: .path("M585 650 H648 V760 H585Z"),
                  fill: "#2B2B2B", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 615, y: 650)),
            Layer(id: "paw-back-far", shape: .path("M580 752 C572 780 580 810 612 814 C640 816 654 794 650 752Z"),
                  fill: "#FFFFFF", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 615, y: 785),
                  parent: "leg-back-far"),
            Layer(id: "leg-front-far", shape: .path("M400 650 H466 V760 H400Z"),
                  fill: "#2B2B2B", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 430, y: 650)),
            Layer(id: "paw-front-far", shape: .path("M396 752 C388 780 396 810 428 814 C456 816 470 794 466 752Z"),
                  fill: "#FFFFFF", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 430, y: 785),
                  parent: "leg-front-far"),
            Layer(id: "leg-back-near", shape: .path("M690 650 H758 V760 H690Z"),
                  fill: "#2B2B2B", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 720, y: 650)),
            Layer(id: "paw-back-near", shape: .path("M686 752 C678 780 686 810 718 814 C746 816 762 794 758 752Z"),
                  fill: "#FFFFFF", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 722, y: 785),
                  parent: "leg-back-near"),
            Layer(id: "leg-front-near", shape: .path("M298 640 H366 V760 H298Z"),
                  fill: "#2B2B2B", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 330, y: 650)),
            Layer(id: "paw-front-near", shape: .path("M294 752 C286 780 294 810 326 814 C354 816 370 794 366 752Z"),
                  fill: "#FFFFFF", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 330, y: 785),
                  parent: "leg-front-near"),
            Layer(id: "body", shape: .path("M290 550 C300 470 420 440 520 440 L650 440 C730 440 782 470 780 560 C780 640 760 700 740 702 L330 702 C290 700 280 620 290 550Z"),
                  fill: "#2B2B2B", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 530, y: 560),
                  motions: [
                      Motion(kind: .breathe, property: .scaleY, from: 1, to: 1.025, periodMs: 2400, intervalMs: nil),
                  ]),
            Layer(id: "ear-left", shape: .path("M196 352 C186 290 192 250 214 232 C240 250 282 290 304 330Z"),
                  fill: "#2B2B2B", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 250, y: 340),
                  motions: [
                      Motion(kind: .drift, property: .rotate, from: -8, to: 4, periodMs: 0, intervalMs: nil),
                  ]),
            Layer(id: "ear-left-inner", shape: .path("M214 330 C210 296 212 270 218 258 C236 274 256 298 266 326Z"),
                  fill: "#F6A3B6", stroke: nil, strokeWidth: 12, rotation: 0,
                  parent: "ear-left"),
            Layer(id: "ear-right", shape: .path("M510 352 C520 290 514 250 492 232 C466 250 424 290 402 330Z"),
                  fill: "#2B2B2B", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 456, y: 340),
                  motions: [
                      Motion(kind: .drift, property: .rotate, from: -4, to: 8, periodMs: 0, intervalMs: nil),
                  ]),
            Layer(id: "ear-right-inner", shape: .path("M492 330 C496 296 494 270 488 258 C470 274 450 298 440 326Z"),
                  fill: "#F6A3B6", stroke: nil, strokeWidth: 12, rotation: 0,
                  parent: "ear-right"),
            Layer(id: "head", shape: .path("M180 400 C176 335 232 316 352 316 C472 316 530 335 526 405 C526 485 444 552 345 554 C250 554 186 486 180 400Z"),
                  fill: "#2B2B2B", stroke: "#111111", strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 350, y: 520),
                  motions: [
                      Motion(kind: .tilt, property: .rotate, from: -3, to: 3, periodMs: 2200, intervalMs: nil),
                  ]),
            Layer(id: "muzzle", shape: .path("M296 456 C296 430 326 422 352 422 C378 422 404 430 404 456 C404 496 378 520 352 520 C326 520 296 496 296 456Z"),
                  fill: "#FFFFFF", stroke: nil, strokeWidth: 12, rotation: 0,
                  parent: "head"),
            Layer(id: "eye-left", shape: .ellipse(cx: 277, cy: 402, rx: 37, ry: 28),
                  fill: "#C5C94F", stroke: "#111111", strokeWidth: 8, rotation: 0,
                  pivot: CGPoint(x: 277, y: 405),
                  motions: [
                      Motion(kind: .blink, property: .scaleY, from: 1, to: 0.1, periodMs: 150, intervalMs: 4500),
                  ],
                  parent: "head"),
            Layer(id: "eye-left-pupil", shape: .ellipse(cx: 280, cy: 402, rx: 13, ry: 21),
                  fill: "#111111", stroke: nil, strokeWidth: 12, rotation: 0,
                  parent: "eye-left"),
            Layer(id: "eye-left-highlight", shape: .ellipse(cx: 287, cy: 392, rx: 5, ry: 5),
                  fill: "#FFFFFF", stroke: nil, strokeWidth: 12, rotation: 0,
                  parent: "eye-left"),
            Layer(id: "eye-right", shape: .ellipse(cx: 427, cy: 402, rx: 37, ry: 28),
                  fill: "#C5C94F", stroke: "#111111", strokeWidth: 8, rotation: 0,
                  pivot: CGPoint(x: 427, y: 405),
                  motions: [
                      Motion(kind: .blink, property: .scaleY, from: 1, to: 0.1, periodMs: 150, intervalMs: 4500),
                  ],
                  parent: "head"),
            Layer(id: "eye-right-pupil", shape: .ellipse(cx: 427, cy: 402, rx: 13, ry: 21),
                  fill: "#111111", stroke: nil, strokeWidth: 12, rotation: 0,
                  parent: "eye-right"),
            Layer(id: "eye-right-highlight", shape: .ellipse(cx: 434, cy: 392, rx: 5, ry: 5),
                  fill: "#FFFFFF", stroke: nil, strokeWidth: 12, rotation: 0,
                  parent: "eye-right"),
            Layer(id: "nose", shape: .path("M334 436 L368 436 L351 456Z"),
                  fill: "#F6A3B6", stroke: "#111111", strokeWidth: 4, rotation: 0,
                  parent: "head"),
            Layer(id: "mouth", shape: .path("M322 480 C338 494 350 482 351 460 C352 482 366 494 382 480"),
                  fill: nil, stroke: "#111111", strokeWidth: 6, rotation: 0,
                  parent: "head"),
            Layer(id: "bib", shape: .path("M318 552 H398 C394 590 386 612 376 632 C340 614 320 586 318 552Z"),
                  fill: "#FFFFFF", stroke: nil, strokeWidth: 12, rotation: 0,
                  pivot: CGPoint(x: 350, y: 552))
        ],
        trotA: ["leg-front-near", "leg-back-far"],
        trotB: ["leg-front-far", "leg-back-near"],
        eyeLayers: ["eye-left", "eye-left-pupil", "eye-left-highlight",
                    "eye-right", "eye-right-pupil", "eye-right-highlight"],
        thinkingLayers: ["eye-left-pupil", "eye-left-highlight", "eye-right-pupil", "eye-right-highlight"],
        thinkingLook: CGSize(width: 0, height: -8),
        nativeFacing: .left
    )

    static func pack(for look: CharacterLook) -> CharacterPack? {
        switch look {
        case .egg: nil
        case .dachshund: dachshund
        case .cat: cat
        }
    }

    func layer(_ id: String) -> Layer? {
        layers.first { $0.id == id }
    }

    func motion(_ kind: Motion.Kind, of id: String) -> Motion? {
        layer(id)?.motions.first { $0.kind == kind }
    }
}
