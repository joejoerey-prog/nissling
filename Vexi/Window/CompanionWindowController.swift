import AppKit
import SwiftUI

@MainActor
final class CompanionWindowController: NSWindowController {
    // Vexi is drawn in a 210-point square and shown at 75% of that (the user's choice,
    // 24 October 2026); the thought bubble keeps its own size.
    static let layoutSize: CGFloat = 210
    static let scale: CGFloat = 0.75
    static let panelSize = CGSize(width: layoutSize * scale, height: layoutSize * scale)
    private let preferences: VexiPreferences
    // Milestone 21a/21d: the view stack of the look that is showing, rebuilt by setLook(_:).
    // Every read below goes through these, so each one sees the current look. The egg's
    // numbers are the same ones this file used before Milestone 21.
    private var stack: CharacterStack
    var look: CharacterLook { stack.look }
    private var geometry: CharacterGeometry { stack.geometry }
    // Milestone 21b: what the dachshund's motion follows (nil for the egg).
    private var packMotion: PackMotionState? { stack.packMotion }
    private let dragView: CompanionDragView
    // Installed only while Vexi is visible, so the pointer is never tracked while hidden.
    private var pointerMonitors: [Any] = []
    private let eyes = CharacterEyes()
    // The bob moves this whole stack, and a reaction (Milestone 3b) moves everything
    // inside it. Inside that, the body sits in two layers (the drag lean outside, the idle
    // wobble inside), the mouth rides on the body in its own layer so it can talk, and
    // each leg has its own layer to swing.
    private var characterView: NSView { stack.characterView }
    private var reactionView: NSView { stack.reactionView }
    private var bodyLean: NSView { stack.bodyLean }
    private var bodyWobble: NSView { stack.bodyWobble }
    private var mouthView: NSView { stack.mouthView }
    private var legViews: [NSView] { stack.legViews }
    // The floating "z z Z" while sleepy, text layers moved only by Core Animation.
    private let snoozeLayers = CharacterAnimator.snoozeSizes.map { _ in CATextLayer() }
    // Milestone 3c: a soft white band that sweeps across the glass now and then, clipped
    // to the egg and riding on the body's wobble and lean.
    private let shimmerLayer = CAGradientLayer()
    private var blinkTask: Task<Void, Never>?
    private var reduceMotionObserver: Any?
    private static let bobAnimationKey = "vexi.idleBob"
    private static let wobbleAnimationKey = "vexi.idleWobble"
    private static let walkAnimationKey = "vexi.walk"
    private static let settleAnimationKey = "vexi.settle"
    private static let talkAnimationKey = "vexi.talk"
    private static let reactionAnimationKey = "vexi.reaction"
    private static let snoozeAnimationKey = "vexi.snooze"
    private static let shimmerAnimationKey = "vexi.shimmer"
    private var bobbingPeriod: TimeInterval?
    // Drag motion: smoothed speeds, the current step period, and a timer that settles
    // Vexi when the pointer stops while the button is still held.
    private var dragVelocity = CGVector.zero
    private var walkingPeriod: TimeInterval?
    private var settleTask: Task<Void, Never>?
    // Milestone 3b: the conversation's mood, whether Vexi has dozed off, and when it was
    // last clicked, dragged or chatted to.
    private var conversationMood: CharacterAnimator.Mood = .idle
    private var isSleepy = false
    private var lastActivity = Date()
    private var sleepyTask: Task<Void, Never>?
    // Step 2: the timer for the next wander, and whether a walk is under way.
    private var wanderTask: Task<Void, Never>?
    private var isWandering = false
    // UI tests only: wander every few seconds rather than every few minutes.
    static let fastWanderArgument = "--vexi-fast-wander"
    private let isFastWander = ProcessInfo.processInfo.arguments.contains(fastWanderArgument)
        && ProcessInfo.processInfo.arguments.contains(VexiPreferences.testPreferencesArgument)

    // An unmoved click on Vexi (the app opens the chat), Hide (the app closes it) and
    // Show (watching resumes if it's on).
    var onClick: (() -> Void)?
    var onHide: (() -> Void)?
    var onShow: (() -> Void)?
    // Vexi doesn't doze off while the chat or a bubble is showing.
    var isChatOpen: (() -> Bool)?
    var isBubbleShowing: (() -> Bool)?

    init(preferences: VexiPreferences) {
        self.preferences = preferences
        stack = Self.makeStack(look: preferences.characterLook, eyes: eyes)
        eyes.companionName = preferences.companionName
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.acceptsMouseMovedEvents = true
        dragView = CompanionDragView(content: stack.characterView, size: Self.panelSize)
        panel.contentView = dragView
        super.init(window: panel)
        // A click is mirrored back first when the dachshund's art is flipped to face left.
        // Read at each hit, so it follows the look after a switch.
        dragView.contains = { [weak self] point, bounds in
            guard let stack = self?.stack else { return false }
            return stack.geometry.contains(stack.packMotion?.mirrored(point, in: bounds) ?? point, bounds)
        }
        dragView.onDragEnded = { [weak self] origin in self?.preferences.position = origin }
        dragView.onMouseReleased = { [weak self] in self?.updatePointerPassThrough() }
        dragView.onClick = { [weak self] in
            self?.clicked()
            self?.onClick?()
        }
        dragView.onPress = { [weak self] in self?.stopWander() }
        dragView.onMotion = { [weak self] velocity in
            self?.noteActivity()
            self?.dragMoved(velocity)
        }
        dragView.onMotionEnded = { [weak self] in self?.settle(animated: true) }
        // Lives for the app's lifetime, like the controller.
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateAnimation() }
        }
        setUpSnooze()
        setUpShimmer()
        applyAppearance()
    }

    required init?(coder: NSCoder) { nil }

    // The views of one look: built the same way at launch and on a switch.
    private struct CharacterStack {
        let look: CharacterLook
        let geometry: CharacterGeometry
        let packMotion: PackMotionState?
        let characterView: NSView
        let reactionView: NSView
        let bodyLean: NSView
        let bodyWobble: NSView
        let mouthView: NSView
        let legViews: [NSView]
    }

    private static func makeStack(look: CharacterLook, eyes: CharacterEyes) -> CharacterStack {
        let pack = CharacterPack.pack(for: look)
        let packMotion = pack.map { PackMotionState(nativeFacing: $0.nativeFacing) }
        let bounds = NSRect(x: 0, y: 0, width: 210, height: 210)
        func layered(_ content: NSView) -> NSView {
            let container = NSView(frame: bounds)
            container.wantsLayer = true
            container.autoresizingMask = [.width, .height]
            content.frame = bounds
            content.autoresizingMask = [.width, .height]
            container.addSubview(content)
            return container
        }
        let legViews: [NSView]
        let bodyWobble: NSView
        let mouthView: NSView
        if let pack {
            // A pack look (Milestone 21a): one static drawing in the body slot, no leg or
            // mouth views, so the walk and talk code finds nothing to move.
            legViews = []
            bodyWobble = layered(NSHostingView(rootView: PackCharacterView(pack: pack, eyes: eyes, motion: packMotion ?? PackMotionState())))
            mouthView = NSView(frame: bounds)
        } else {
            legViews = CharacterSilhouette.legs.indices.map { index in
                layered(NSHostingView(rootView: VexiCharacterView(eyes: eyes, part: .leg(index))))
            }
            bodyWobble = layered(NSHostingView(rootView: VexiCharacterView(eyes: eyes, part: .body)))
            mouthView = layered(NSHostingView(rootView: VexiCharacterView(eyes: eyes, part: .mouth)))
            bodyWobble.addSubview(mouthView)
        }
        let bodyLean = layered(bodyWobble)
        let reactionView = NSView(frame: bounds)
        reactionView.wantsLayer = true
        reactionView.autoresizingMask = [.width, .height]
        legViews.forEach(reactionView.addSubview)
        reactionView.addSubview(bodyLean)
        let characterView = NSView(frame: bounds)
        characterView.wantsLayer = true
        characterView.addSubview(reactionView)
        return CharacterStack(look: look, geometry: CharacterGeometry.geometry(for: look), packMotion: packMotion,
                              characterView: characterView, reactionView: reactionView, bodyLean: bodyLean,
                              bodyWobble: bodyWobble, mouthView: mouthView, legViews: legViews)
    }

    // Milestone 21e: the name changed in Settings; VoiceOver says the new one at once.
    func setName() {
        eyes.companionName = preferences.companionName
        applyAppearance()
    }

    // Milestone 21d: switches the look live. The window, the drag view, the eyes (so every
    // badge and the mood) and the saved settings stay as they are; the caller saves the choice.
    func setLook(_ newLook: CharacterLook) {
        guard newLook != stack.look else { return }
        stopWander()
        settle(animated: false)
        bobbingPeriod = nil
        walkingPeriod = nil
        shimmerLayer.removeAnimation(forKey: Self.shimmerAnimationKey)
        shimmerLayer.removeFromSuperlayer()
        stack = Self.makeStack(look: newLook, eyes: eyes)
        dragView.setContent(stack.characterView)
        attachSnooze()
        setUpShimmer()
        applyAppearance()
        updateAnimation()
        updatePointerPassThrough()
    }

    var opacity: Double { preferences.opacity }
    var isClickThroughEnabled: Bool { preferences.isClickThroughEnabled }
    var isAnimationPaused: Bool { preferences.isAnimationPaused }
    var isWanderEnabled: Bool { preferences.isWanderEnabled }

    // The Let Vexi Wander switch (Milestone 3b). Off stops a walk at once.
    func setWanderEnabled(_ enabled: Bool) {
        preferences.isWanderEnabled = enabled
        if !enabled { stopWander() }
    }

    // Shows the companion only if it was not hidden when Vexi last quit.
    func restoreOnLaunch() {
        if !preferences.isHidden { showCompanion() }
    }

    func showCompanion() {
        guard let window else { return }
        // Re-establish a visible position each time, including after display changes.
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            window.setFrameOrigin(ScreenBounds.restoredOrigin(
                saved: preferences.position,
                size: window.frame.size,
                visibleFrames: NSScreen.screens.map(\.visibleFrame),
                fallback: screen.visibleFrame
            ))
        }
        window.orderFrontRegardless()
        preferences.isHidden = false
        startPointerTracking()
        updatePointerPassThrough()
        updateAnimation()
        onShow?()
    }

    func hideCompanion() {
        window?.orderOut(nil)
        preferences.isHidden = true
        stopPointerTracking()
        updateAnimation()
        onHide?()
    }

    // Shows the conversation mood in the eyes; thinking also slows the bob. A reply that
    // lands while the chat is closed gets a happy bounce.
    func setMood(_ mood: CharacterAnimator.Mood) {
        guard conversationMood != mood else { return }
        if mood == .notification {
            react(.bounce)
            packMotion?.wag()
        }
        conversationMood = mood
        applyMood()
    }

    // Milestone 3b. A click, a drag or chatting: Vexi wakes up if it dozed off, and the
    // 20 minutes before it gets sleepy start again.
    func noteActivity() {
        stopWander()
        lastActivity = Date()
        wake()
        scheduleSleepy()
    }

    // A bubble line appears: Vexi wakes up and its mouth talks for a moment. A bubble
    // doesn't count as activity, so Vexi can doze off again once it's gone.
    func talk() {
        stopWander()
        wake()
        scheduleSleepy()
        // A reply arriving wags the dachshund's tail (Milestone 21b).
        packMotion?.wag()
        guard CharacterAnimator.policy(
            isVisible: window?.isVisible ?? false,
            isPaused: preferences.isAnimationPaused,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ).talk, let layer = mouthView.layer, let top = geometry.mouthTop else { return }
        // The mouth opens down from its top edge.
        let talk = CAKeyframeAnimation(keyPath: "transform")
        talk.values = CharacterAnimator.talkScales.map { scale in
            Self.transform(CATransform3DMakeScale(1 - (scale - 1) * 0.15, scale, 1), about: top, in: layer)
        }
        talk.duration = CharacterAnimator.talkDuration
        talk.calculationMode = .cubic
        layer.add(talk, forKey: Self.talkAnimationKey)
    }

    // A short one-off squash, hop, bounce or jiggle of the whole character.
    func react(_ reaction: CharacterAnimator.Reaction) {
        guard isMotionAllowed, let layer = reactionView.layer else { return }
        // Milestone 3c: a jab also flashes orange for a moment.
        if reaction == .hop {
            eyes.isFlashing = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(CharacterTheme.jabFlash))
                self?.eyes.isFlashing = false
            }
        }
        let motion = CharacterAnimator.motion(for: reaction)
        let base = bodyBase
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = motion.poses.map { pose in
            CATransform3DConcat(
                Self.transform(CATransform3DMakeScale(pose.scaleX, pose.scaleY, 1), about: base, in: layer),
                CATransform3DMakeTranslation(0, pose.lift, 0)
            )
        }
        animation.duration = motion.duration
        animation.calculationMode = .cubic
        layer.add(animation, forKey: Self.reactionAnimationKey)
    }

    // The eye badge shown while Vexi is watching your work, and the eyes held shut while
    // an excluded app or window is in front.
    func setWatching(_ watching: Bool, eyesShut: Bool = false, passwordPaused: Bool = false) {
        guard eyes.isWatching != watching || eyes.areShut != (eyesShut || passwordPaused)
            || eyes.isPasswordPaused != passwordPaused else { return }
        eyes.isWatching = watching
        eyes.areShut = eyesShut || passwordPaused
        eyes.isPasswordPaused = passwordPaused
        applyAppearance()
    }

    // Milestone 7d: the latest comment that timed out unseen, shown as a cyan dot until
    // a click on Vexi opens the chat with it.
    private(set) var missedComment: String?

    func setMissedComment(_ text: String?) {
        missedComment = text
        guard eyes.hasMissedComment != (text != nil) else { return }
        eyes.hasMissedComment = text != nil
        applyAppearance()
    }

    // The red mic badge while listening (Milestone 9).
    func setListening(_ listening: Bool) {
        guard eyes.isListening != listening else { return }
        eyes.isListening = listening
        applyAppearance()
    }

    // Pulses the eye badge when Vexi reads the screen (Milestone 5c).
    func flashScreenRead() {
        eyes.isReadingScreen = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            self?.eyes.isReadingScreen = false
        }
    }

    // The cloud badge shown while chat replies go to a cloud model (Milestone 4c).
    func setUsesCloud(_ usesCloud: Bool) {
        guard eyes.usesCloud != usesCloud else { return }
        eyes.usesCloud = usesCloud
        applyAppearance()
    }

    func setAnimationPaused(_ paused: Bool) {
        preferences.isAnimationPaused = paused
        updateAnimation()
    }

    func setOpacity(_ opacity: Double) {
        preferences.opacity = opacity
        applyAppearance()
    }

    func setClickThrough(_ enabled: Bool) {
        preferences.isClickThroughEnabled = enabled
        applyAppearance()
    }

    // Pointer coordinates only: no event content is read, stored or sent anywhere.
    // The global monitor sees moves over other apps, while the panel ignores events;
    // the local monitor sees moves delivered to Vexi itself.
    private func startPointerTracking() {
        guard pointerMonitors.isEmpty else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePointerPassThrough() }
        }) {
            pointerMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updatePointerPassThrough() }
            return event
        }) {
            pointerMonitors.append(local)
        }
    }

    private func stopPointerTracking() {
        pointerMonitors.forEach(NSEvent.removeMonitor)
        pointerMonitors.removeAll()
    }

    // The panel accepts mouse events only while the pointer is over the character's
    // silhouette, so clicks on its transparent surround reach the windows behind.
    private func updatePointerPassThrough() {
        guard let window, window.isVisible, !dragView.isDragging else { return }
        if preferences.isClickThroughEnabled {
            window.ignoresMouseEvents = true
            return
        }
        let pointInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let pointInView = dragView.convert(pointInWindow, from: nil)
        window.ignoresMouseEvents = !geometry.contains(packMotion?.mirrored(pointInView, in: dragView.bounds) ?? pointInView, dragView.bounds)
    }

    // Applies CharacterAnimator's policy: nothing runs while hidden or paused, and
    // Reduce Motion stops the bob but keeps the blink.
    private func updateAnimation() {
        let policy = CharacterAnimator.policy(
            isVisible: window?.isVisible ?? false,
            isPaused: preferences.isAnimationPaused,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        packMotion?.allowsMotion = policy.bob
        setBobbing(policy.bob)
        setBlinking(policy.blink)
        setWobbling(policy.bob)
        setSnoozing(policy.react && eyes.mood == .sleepy)
        // Milestone 3c: colours fade between moods unless Reduce Motion is on; the shimmer
        // runs only while motion is allowed and Vexi isn't sleepy.
        eyes.fadesColours = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !policy.react { eyes.isFlashing = false }
        setShimmering(CharacterTheme.shimmers(mood: eyes.mood, motionAllowed: policy.react))
        if !policy.bob { settle(animated: false) }
        if !policy.react {
            mouthView.layer?.removeAnimation(forKey: Self.talkAnimationKey)
            reactionView.layer?.removeAnimation(forKey: Self.reactionAnimationKey)
        }
        // The wander timer needs motion; the sleepy timer only visible and not paused.
        if policy.wander {
            scheduleWander()
        } else {
            wanderTask?.cancel()
            wanderTask = nil
            stopWander()
        }
        if policy.blink {
            scheduleSleepy()
        } else {
            sleepyTask?.cancel()
            sleepyTask = nil
            if isSleepy {
                isSleepy = false
                applyMood()
            }
        }
    }

    // The mood the eyes show: sleepy only replaces idle.
    private func applyMood() {
        let mood = CharacterAnimator.displayedMood(conversation: conversationMood, isSleepy: isSleepy)
        guard eyes.mood != mood else { return }
        eyes.mood = mood
        updateAnimation()
    }

    private func clicked() {
        let wasSleepy = isSleepy
        noteActivity()
        if !wasSleepy { react(.jiggle) }
        packMotion?.wag()
    }

    // Opens the eyes with a quick blink and a stretch.
    private func wake() {
        guard isSleepy else { return }
        isSleepy = false
        applyMood()
        react(.wake)
        eyes.isBlinking = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(CharacterAnimator.blinkDuration))
            self?.eyes.isBlinking = false
        }
    }

    // Waits until 20 minutes have passed since the last activity, then dozes off unless
    // the chat or a bubble is showing, in which case it checks again a minute later.
    private func scheduleSleepy() {
        guard sleepyTask == nil, !isSleepy,
              window?.isVisible == true, !preferences.isAnimationPaused else { return }
        sleepyTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let idle = self.map({ Date().timeIntervalSince($0.lastActivity) }) else { return }
                if let self, CharacterAnimator.shouldGetSleepy(
                    idleFor: idle,
                    isChatOpen: self.isChatOpen?() ?? false,
                    isBubbleShowing: self.isBubbleShowing?() ?? false
                ) {
                    self.sleepyTask = nil
                    self.isSleepy = true
                    self.applyMood()
                    return
                }
                let wait = max(CharacterAnimator.sleepyDelay - idle, CharacterAnimator.sleepyRecheck)
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    // Where the letters start, by the top right of Vexi's head, in the view's own
    // coordinates (y up); each then climbs further up and right than the one before,
    // staying inside the 210-point panel.
    private var snoozeStart: CGPoint { geometry.snoozeStart }

    private func snoozeEnd(_ index: Int) -> CGPoint {
        let step = CGFloat(index + 1)
        return CGPoint(x: snoozeStart.x + 14 * step,
                       y: snoozeStart.y + CharacterAnimator.snoozeRise * step / 3 - 2)
    }

    // The letters: white, heavy and rounded, with an indigo outline and a soft shadow so
    // they stand out on light and dark desktops. They start out invisible.
    private func setUpSnooze() {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        for (index, layer) in snoozeLayers.enumerated() {
            let size = CharacterAnimator.snoozeSizes[index]
            let base = NSFont.systemFont(ofSize: size, weight: .heavy)
            let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
            layer.string = NSAttributedString(string: index == snoozeLayers.count - 1 ? "Z" : "z", attributes: [
                .font: font,
                .foregroundColor: NSColor.white,
                .strokeColor: NSColor(calibratedRed: 0.32, green: 0.24, blue: 0.72, alpha: 1),
                .strokeWidth: -4,
            ])
            layer.alignmentMode = .center
            layer.contentsScale = scale
            layer.bounds = CGRect(x: 0, y: 0, width: size * 1.1, height: size * 1.3)
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.45
            layer.shadowRadius = 2.5
            layer.shadowOffset = .zero
        }
        attachSnooze()
    }

    // Puts the letters on the current reaction view at the current look's start point,
    // invisible and still. Adding a layer elsewhere moves it from its old parent.
    private func attachSnooze() {
        for layer in snoozeLayers {
            layer.removeAllAnimations()
            layer.position = snoozeStart
            layer.opacity = 0
            reactionView.layer?.addSublayer(layer)
        }
    }

    // The shimmer: a diagonal white band, clipped to the egg, starting off the glass.
    private func setUpShimmer() {
        // The shimmer is the glass egg's; a pack look has none.
        guard look == .egg else { return }
        bodyWobble.layer?.addSublayer(shimmerLayer)
        guard shimmerLayer.mask == nil else { return }
        let body = CharacterSilhouette.body
        // The egg in SwiftUI's coordinates (y down), flipped into the layer's (y up).
        let rect = CGRect(x: 105 + body.centreOffset.dx - body.size.width / 2,
                          y: 105 - body.centreOffset.dy - body.size.height / 2,
                          width: body.size.width, height: body.size.height)
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 210)
        let mask = CAShapeLayer()
        mask.path = EggShape(topFraction: body.topFraction).path(in: rect).cgPath.copy(using: &flip)
        shimmerLayer.frame = CGRect(x: 0, y: 0, width: 210, height: 210)
        shimmerLayer.mask = mask
        let peak = NSColor.white.withAlphaComponent(CharacterTheme.shimmerPeak).cgColor
        shimmerLayer.colors = [NSColor.clear.cgColor, peak, NSColor.clear.cgColor]
        shimmerLayer.startPoint = CGPoint(x: 0, y: 1)
        shimmerLayer.endPoint = CGPoint(x: 1, y: 0)
        shimmerLayer.locations = [-0.3, -0.15, 0]
    }

    // Sweeps the band across once at the start of each cycle, then waits.
    private func setShimmering(_ enabled: Bool) {
        let isShimmering = shimmerLayer.animation(forKey: Self.shimmerAnimationKey) != nil
        if !enabled, isShimmering { shimmerLayer.removeAnimation(forKey: Self.shimmerAnimationKey) }
        guard enabled, !isShimmering else { return }
        let sweep = CABasicAnimation(keyPath: "locations")
        sweep.fromValue = [-0.3, -0.15, 0]
        sweep.toValue = [1, 1.15, 1.3]
        sweep.duration = CharacterTheme.shimmerSweep
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let cycle = CAAnimationGroup()
        cycle.animations = [sweep]
        cycle.duration = CharacterTheme.shimmerCycle
        cycle.repeatCount = .infinity
        shimmerLayer.add(cycle, forKey: Self.shimmerAnimationKey)
    }

    // Floats the letters up one after another and fades them out every few seconds
    // while Vexi is sleepy.
    private func setSnoozing(_ enabled: Bool) {
        for (index, layer) in snoozeLayers.enumerated() {
            let isSnoozing = layer.animation(forKey: Self.snoozeAnimationKey) != nil
            if !enabled, isSnoozing { layer.removeAnimation(forKey: Self.snoozeAnimationKey) }
            guard enabled, !isSnoozing else { continue }
            let start = CFTimeInterval(index) * CharacterAnimator.snoozeStagger
            let rise = CABasicAnimation(keyPath: "position")
            rise.fromValue = snoozeStart
            rise.toValue = snoozeEnd(index)
            rise.beginTime = start
            rise.duration = CharacterAnimator.snoozeFloat
            rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.5
            grow.toValue = 1
            grow.beginTime = start
            grow.duration = CharacterAnimator.snoozeFloat
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.15, 0.7, 1]
            fade.beginTime = start
            fade.duration = CharacterAnimator.snoozeFloat
            let snooze = CAAnimationGroup()
            snooze.animations = [rise, grow, fade]
            snooze.duration = CharacterAnimator.snoozeCycle
            snooze.repeatCount = .infinity
            layer.add(snooze, forKey: Self.snoozeAnimationKey)
        }
    }

    private var isMotionAllowed: Bool {
        CharacterAnimator.policy(
            isVisible: window?.isVisible ?? false,
            isPaused: preferences.isAnimationPaused,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ).bob
    }

    // A transform applied about a point in the view's own coordinates (y up), whatever
    // the layer's anchor point.
    private static func transform(_ operation: CATransform3D, about point: CGPoint, in layer: CALayer) -> CATransform3D {
        let x = point.x - layer.anchorPoint.x * layer.bounds.width
        let y = point.y - layer.anchorPoint.y * layer.bounds.height
        return CATransform3DConcat(
            CATransform3DConcat(CATransform3DMakeTranslation(-x, -y, 0), operation),
            CATransform3DMakeTranslation(x, y, 0)
        )
    }

    // The bottom of the egg, where the body squashes and leans from.
    private var bodyBase: CGPoint { geometry.bodyBase }

    // The slow jelly squash on top of the bob, run entirely by Core Animation.
    private func setWobbling(_ enabled: Bool) {
        guard let layer = bodyWobble.layer else { return }
        let isWobbling = layer.animation(forKey: Self.wobbleAnimationKey) != nil
        if !enabled, isWobbling { layer.removeAnimation(forKey: Self.wobbleAnimationKey) }
        guard enabled, !isWobbling else { return }
        let amount = CharacterAnimator.wobbleAmount
        let wobble = CABasicAnimation(keyPath: "transform")
        wobble.fromValue = CATransform3DIdentity
        wobble.toValue = Self.transform(CATransform3DMakeScale(1 + amount, 1 - amount, 1), about: bodyBase, in: layer)
        wobble.duration = CharacterAnimator.wobblePeriod / 2
        wobble.autoreverses = true
        wobble.repeatCount = .infinity
        wobble.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(wobble, forKey: Self.wobbleAnimationKey)
    }

    // Every few minutes, checks whether Vexi may wander and, if so, takes a walk.
    private func scheduleWander() {
        guard wanderTask == nil, window?.isVisible == true else { return }
        let fast = isFastWander
        wanderTask = Task { [weak self] in
            var generator = SystemRandomNumberGenerator()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CharacterAnimator.nextWanderDelay(fast: fast, using: &generator)))
                guard !Task.isCancelled, let self else { return }
                if CharacterAnimator.shouldWander(
                    isEnabled: self.preferences.isWanderEnabled,
                    policy: CharacterAnimator.policy(
                        isVisible: self.window?.isVisible ?? false,
                        isPaused: self.preferences.isAnimationPaused,
                        reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    ),
                    isChatOpen: self.isChatOpen?() ?? false,
                    isBubbleShowing: self.isBubbleShowing?() ?? false,
                    isDragging: self.dragView.isDragging,
                    isSleepy: self.isSleepy
                ) {
                    await self.wander(using: &generator)
                }
            }
        }
    }

    // A short walk left or right with AppKit's animated move, legs walking and body
    // leaning, then the usual springy settle. The saved home position isn't changed.
    private func wander(using generator: inout SystemRandomNumberGenerator) async {
        guard let window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let frame = window.frame
        let allowed = visible.minX...max(visible.minX, visible.maxX - frame.width)
        guard let targetX = CharacterAnimator.wanderTarget(
            currentX: frame.minX,
            homeX: preferences.position?.x ?? frame.minX,
            distance: CGFloat.random(in: CharacterAnimator.wanderDistance, using: &generator),
            goRight: Bool.random(using: &generator),
            allowedX: allowed
        ) else { return }
        let target = ScreenBounds.clamp(NSPoint(x: targetX, y: frame.minY), size: frame.size, to: visible)
        let dx = target.x - frame.minX
        let duration = TimeInterval(abs(dx) / CharacterAnimator.wanderSpeed)
        isWandering = true
        pose(forVelocity: CGVector(dx: dx > 0 ? CharacterAnimator.wanderSpeed : -CharacterAnimator.wanderSpeed, dy: 0))
        // The completion-handler form, so this doesn't pick the async overload. The walk
        // ends after the sleep below, unless a stop has already ended it. Only setFrame
        // animates through a window's animator; setFrameOrigin there does nothing.
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            window.animator().setFrame(NSRect(origin: target, size: frame.size), display: true)
        }, completionHandler: nil)
        try? await Task.sleep(for: .seconds(duration))
        guard isWandering else { return }
        isWandering = false
        settle(animated: true)
        updatePointerPassThrough()
    }

    // Stops a walk where Vexi is now: a click, a drag, the chat, a bubble or the switch.
    private func stopWander() {
        guard isWandering, let window else { return }
        isWandering = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            window.animator().setFrame(window.frame, display: true)
        }
        settle(animated: true)
    }

    // Lean and stretch with the drag, and walk while it's moving fast enough.
    private func dragMoved(_ velocity: CGVector) {
        guard isMotionAllowed else { return }
        dragVelocity = CGVector(dx: dragVelocity.dx * 0.6 + velocity.dx * 0.4,
                                dy: dragVelocity.dy * 0.6 + velocity.dy * 0.4)
        pose(forVelocity: dragVelocity)
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.settle(animated: true)
        }
    }

    // The lean, stretch and stride for a horizontal speed, shared by dragging and wandering.
    private func pose(forVelocity velocity: CGVector) {
        // The dachshund faces the way it moves (Milestone 21b).
        if packMotion?.face(forVelocity: velocity.dx) == true { updatePointerPassThrough() }
        guard let layer = bodyLean.layer else { return }
        let lean = CharacterAnimator.lean(forHorizontalSpeed: velocity.dx)
        let operation = CATransform3DConcat(
            CATransform3DMakeScale(1 + lean.stretch, 1 - lean.stretch, 1),
            CATransform3DMakeRotation(-lean.degrees * .pi / 180, 0, 0, 1)
        )
        layer.removeAnimation(forKey: Self.settleAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = Self.transform(operation, about: bodyBase, in: layer)
        CATransaction.commit()
        setWalking(period: CharacterAnimator.stepPeriod(forSpeed: hypot(velocity.dx, velocity.dy)))
    }

    // Swings the legs in turn about their hips; a period change under 15% keeps the
    // current stride so the legs don't jump on every pointer event.
    private func setWalking(period: TimeInterval?) {
        if let current = walkingPeriod, let period, abs(period - current) / current < 0.15 { return }
        walkingPeriod = period
        packMotion?.setStep(period: period)
        for (index, leg) in legViews.enumerated() {
            guard let layer = leg.layer else { continue }
            guard let period else {
                standStill(layer)
                continue
            }
            let hip = CharacterSilhouette.legs[index][0].from
            let pivot = CGPoint(x: 105 + hip.dx, y: 105 + hip.dy)
            let angle = CharacterAnimator.legSwingDegrees * .pi / 180 * (index == 0 ? 1 : -1)
            let walk = CABasicAnimation(keyPath: "transform")
            walk.fromValue = Self.transform(CATransform3DMakeRotation(angle, 0, 0, 1), about: pivot, in: layer)
            walk.toValue = Self.transform(CATransform3DMakeRotation(-angle, 0, 0, 1), about: pivot, in: layer)
            walk.duration = period / 2
            walk.autoreverses = true
            walk.repeatCount = .infinity
            walk.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(walk, forKey: Self.walkAnimationKey)
        }
    }

    // Brings a leg back to standing from wherever it is mid-step.
    private func standStill(_ layer: CALayer) {
        guard layer.animation(forKey: Self.walkAnimationKey) != nil else { return }
        let current = layer.presentation()?.transform ?? CATransform3DIdentity
        layer.removeAnimation(forKey: Self.walkAnimationKey)
        let rest = CABasicAnimation(keyPath: "transform")
        rest.fromValue = current
        rest.toValue = CATransform3DIdentity
        rest.duration = 0.15
        layer.add(rest, forKey: Self.settleAnimationKey)
    }

    // Stops walking and springs the body back upright with a short jelly wobble.
    private func settle(animated: Bool) {
        settleTask?.cancel()
        settleTask = nil
        dragVelocity = .zero
        guard let layer = bodyLean.layer else { return }
        if animated {
            setWalking(period: nil)
        } else {
            walkingPeriod = nil
            legViews.forEach { $0.layer?.removeAllAnimations() }
        }
        let current = layer.presentation()?.transform ?? layer.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
        guard animated, !CATransform3DIsIdentity(current) else {
            layer.removeAnimation(forKey: Self.settleAnimationKey)
            return
        }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = current
        spring.toValue = CATransform3DIdentity
        spring.mass = 1
        spring.stiffness = CharacterAnimator.settleStiffness
        spring.damping = CharacterAnimator.settleDamping
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: Self.settleAnimationKey)
    }

    // Moves the hosted character's layer, so the window server composites the motion
    // without SwiftUI redrawing the character or its glass.
    private func setBobbing(_ enabled: Bool) {
        guard let layer = characterView.layer else { return }
        let period = CharacterAnimator.bobPeriod(for: eyes.mood)
        var isBobbing = layer.animation(forKey: Self.bobAnimationKey) != nil
        if isBobbing, !enabled || bobbingPeriod != period {
            layer.removeAnimation(forKey: Self.bobAnimationKey)
            bobbingPeriod = nil
            isBobbing = false
        }
        if enabled, !isBobbing {
            let bob = CABasicAnimation(keyPath: "transform.translation.y")
            bob.fromValue = 0
            bob.toValue = CharacterAnimator.bobAmplitude
            bob.duration = period / 2
            bob.autoreverses = true
            bob.repeatCount = .infinity
            bob.isAdditive = true
            bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(bob, forKey: Self.bobAnimationKey)
            bobbingPeriod = period
        }
    }

    private func setBlinking(_ enabled: Bool) {
        guard enabled else {
            blinkTask?.cancel()
            blinkTask = nil
            eyes.isBlinking = false
            return
        }
        guard blinkTask == nil else { return }
        blinkTask = Task { [weak self] in
            var generator = SystemRandomNumberGenerator()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CharacterAnimator.nextBlinkDelay(using: &generator)))
                guard !Task.isCancelled, let eyes = self?.eyes else { return }
                eyes.isBlinking = true
                try? await Task.sleep(for: .seconds(CharacterAnimator.blinkDuration))
                eyes.isBlinking = false
            }
        }
    }

    private func applyAppearance() {
        window?.alphaValue = CGFloat(preferences.opacity)
        updatePointerPassThrough()
        dragView.setAccessibilityValue(
            "Opacity \(Int((preferences.opacity * 100).rounded()))%, click-through "
                + (preferences.isClickThroughEnabled ? "on" : "off")
        )
        // The label, not the value, so the accepted Milestone 2 value checks are unchanged.
        let name = eyes.companionName
        let state = eyes.isPasswordPaused ? "\(name) companion, eyes shut while a password field is in use"
            : eyes.areShut ? "\(name) companion, eyes shut on an excluded window"
            : eyes.isWatching ? "\(name) companion, watching your work" : "\(name) companion"
        let cloud = eyes.usesCloud ? ", using a cloud model" : ""
        dragView.setAccessibilityLabel(state + cloud + (eyes.isListening ? ", listening" : "")
            + (eyes.hasMissedComment ? ", missed a comment" : ""))
    }
}

// Hosts the character and moves the panel when it is dragged, keeping the whole panel
// inside the visible frame of the display under the pointer.
@MainActor
private final class CompanionDragView: NSView {
    var onDragEnded: ((NSPoint) -> Void)?
    var onMouseReleased: (() -> Void)?
    var onClick: (() -> Void)?
    // The pointer's velocity in points per second while dragging, and the drag's end.
    var onMotion: ((CGVector) -> Void)?
    var onMotionEnded: (() -> Void)?
    // A press on Vexi, before any drag or click (Milestone 3b stops a wander).
    var onPress: (() -> Void)?
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var lastSample: (mouse: NSPoint, time: TimeInterval)?
    // Set once the pointer moves past DragThreshold; until then a press is a click.
    private var hasMoved = false
    var isDragging: Bool { dragStart != nil }

    // The character is laid out in a 210-point square, shown at the panel's smaller size
    // (24 October 2026): the view's bounds stay 210 while its frame shrinks, so the drawing,
    // the click outline and every animation scale together.
    // Set by the controller, which reads its current look at each hit.
    var contains: (CGPoint, CGRect) -> Bool = { _, _ in false }
    private var content: NSView?

    init(content: NSView, size: CGSize) {
        super.init(frame: NSRect(origin: .zero, size: size))
        setBoundsSize(NSSize(width: CompanionWindowController.layoutSize, height: CompanionWindowController.layoutSize))
        setContent(content)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("VexiCompanion")
        setAccessibilityLabel("Nissling companion")
    }

    required init?(coder: NSCoder) { nil }

    // Swaps the hosted character (a look switch) without touching the drag state.
    func setContent(_ view: NSView) {
        content?.removeFromSuperview()
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        content = view
    }

    // Receive clicks on the character's silhouette, including on the glass views,
    // but not on the transparent surround of the panel.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        let local = convert(point, from: superview)
        return contains(local, bounds) ? self : nil
    }

    // The non-activating panel is never key, so the first click must start a drag.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        onPress?()
        dragStart = (NSEvent.mouseLocation, window.frame.origin)
        lastSample = (NSEvent.mouseLocation, event.timestamp)
        hasMoved = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let start = dragStart else { return }
        let mouse = NSEvent.mouseLocation
        if !hasMoved {
            guard DragThreshold.isExceeded(from: start.mouse, to: mouse) else { return }
            hasMoved = true
        }
        let proposed = NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                               y: start.origin.y + mouse.y - start.mouse.y)
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? window.screen ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        window.setFrameOrigin(ScreenBounds.clamp(proposed, size: window.frame.size, to: visible))
        if let last = lastSample, event.timestamp > last.time {
            let elapsed = event.timestamp - last.time
            onMotion?(CGVector(dx: (mouse.x - last.mouse.x) / elapsed, dy: (mouse.y - last.mouse.y) / elapsed))
        }
        lastSample = (mouse, event.timestamp)
    }

    override func mouseUp(with event: NSEvent) {
        guard let window, let start = dragStart else { return }
        dragStart = nil
        lastSample = nil
        if hasMoved { onMotionEnded?() }
        if window.frame.origin != start.origin { onDragEnded?(window.frame.origin) }
        onMouseReleased?()
        if !hasMoved { onClick?() }
    }
}
