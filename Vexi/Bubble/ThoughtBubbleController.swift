import AppKit
import Observation
import SwiftUI

// The thought bubble above Vexi's head. It shows one short line of text at a time: a
// notice about watching, a comment, or a due reminder (7c). It follows the companion when
// dragged and hides itself after a while, sooner unless the pointer is over it. A reminder
// stays until Done or Snooze, and nothing else replaces it.
@MainActor
final class ThoughtBubbleController: NSObject {
    static let visibleDuration: Duration = .seconds(12)
    static let hoverDuration: Duration = .seconds(20)
    // Milestone 7d: comments stay longer, so they're harder to miss (decision H2).
    static let commentDuration: Duration = .seconds(30)
    static let commentHoverDuration: Duration = .seconds(45)
    // UI tests with fast comments: a comment times out in a few seconds.
    static let fastCommentDuration: Duration = .seconds(6)

    enum Kind: Equatable {
        // About Vexi itself, such as "Watching". Clicking it opens the chat.
        case notice
        // Something Vexi said. Clicking it opens the chat with it as Vexi's last message.
        case comment
        // A reminder that's due. Clicking it opens the chat with it too, but it stays up.
        case reminder(UUID)
        // The once-a-day "anything worth keeping?" question (20c F3). Clicking it opens the chat with
        // `note: ` typed and adds no message.
        case ask

        var isReminder: Bool {
            if case .reminder = self { return true }
            return false
        }
    }

    private let preferences: VexiPreferences
    private let panel: NSPanel
    private let content = BubbleContent()
    private weak var companion: NSWindow?
    private var moveObserver: Any?
    private var hideTask: Task<Void, Never>?

    // Set by the app delegate: open the chat, adding the text first for a comment; and
    // "Less like this" on a comment.
    var onOpen: ((String, Kind) -> Void)?
    var onLessLikeThis: ((String) -> Void)?
    // A reminder's Done and Snooze buttons (7c).
    var onReminderDone: ((UUID) -> Void)?
    var onReminderSnooze: ((UUID) -> Void)?
    // A comment timed out without being clicked, dismissed or marked (Milestone 7d).
    var onMissedComment: ((String) -> Void)?
    private let isFastComments = ProcessInfo.processInfo.arguments.contains(CommentEngine.fastCommentsArgument)
        && ProcessInfo.processInfo.arguments.contains(VexiPreferences.testPreferencesArgument)
    // A line has just appeared, so Vexi's mouth can talk (Milestone 3b).
    var onShown: (() -> Void)?

    init(preferences: VexiPreferences) {
        self.preferences = preferences
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: ScreenBounds.bubbleMinimumSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: ThoughtBubbleView(
            content: content,
            onOpen: { [weak self] in self?.open() },
            onDismiss: { [weak self] in self?.hide() },
            onLessLikeThis: { [weak self] in self?.lessLikeThis() },
            onReminder: { [weak self] done in self?.answerReminder(done: done) },
            onHover: { [weak self] hovering in self?.scheduleHide(hovering: hovering) }
        ))
    }

    var isVisible: Bool { panel.isVisible }
    var text: String { content.text }
    var isShowingReminder: Bool { panel.isVisible && content.reminderID != nil }

    // The bubble stays beside this window while it moves.
    func attach(to companion: NSWindow) {
        self.companion = companion
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: companion, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
    }

    // Shown only while Vexi is visible; the text replaces anything already shown. Returns whether it
    // showed, so the daily question can record the day only when it really did.
    @discardableResult
    func show(_ text: String, kind: Kind) -> Bool {
        guard let companion, companion.isVisible else { return false }
        // A due reminder isn't covered up by a notice or a comment.
        if isShowingReminder, !kind.isReminder { return false }
        // A comment replaced before anyone touched it was missed too (Milestone 7d).
        if panel.isVisible, content.kind == .comment { onMissedComment?(content.text) }
        content.text = text
        content.kind = kind
        content.size = Self.size(for: text)
        panel.setContentSize(content.size)
        // Always solid so the text stays readable, whatever Vexi's own opacity.
        panel.alphaValue = 1
        reposition()
        panel.orderFrontRegardless()
        scheduleHide(hovering: false)
        onShown?()
        return true
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        panel.orderOut(nil)
    }

    private func open() {
        let text = content.text
        let kind = content.kind
        // A reminder stays up until Done or Snooze.
        if content.reminderID == nil { hide() }
        onOpen?(text, kind)
    }

    private func answerReminder(done: Bool) {
        guard let id = content.reminderID else { return }
        hide()
        if done { onReminderDone?(id) } else { onReminderSnooze?(id) }
    }

    private func lessLikeThis() {
        let text = content.text
        hide()
        onLessLikeThis?(text)
    }

    private func reposition() {
        guard let frame = companion?.frame else { return }
        let screen = NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let placement = ScreenBounds.bubbleOrigin(bubbleSize: content.size, companionFrame: frame, visible: visible)
        content.isBelow = placement.isBelow
        panel.setFrameOrigin(placement.origin)
    }

    // Big enough for the whole line: wider for a long line, then as tall as it needs.
    static func size(for text: String) -> CGSize {
        let width = ScreenBounds.bubbleWidth(forCharacterCount: text.count)
        let font = NSFont.preferredFont(forTextStyle: .callout)
        let bounds = NSAttributedString(string: text, attributes: [.font: font]).boundingRect(
            with: CGSize(width: ScreenBounds.bubbleTextWidth(forBubbleWidth: width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        // A little slack, as SwiftUI's line breaking can differ slightly from AppKit's.
        return ScreenBounds.bubbleSize(width: width, textHeight: bounds.height.rounded(.up) + 6)
    }

    // Comments stay up longer than notices; a reminder stays until Done or Snooze. A
    // comment that runs out of time unseen is passed on as missed.
    private func scheduleHide(hovering: Bool) {
        guard panel.isVisible, content.reminderID == nil else { return }
        let isComment = content.kind == .comment
        let delay: Duration = switch (isComment, hovering) {
        case (true, _) where isFastComments: Self.fastCommentDuration
        case (true, false): Self.commentDuration
        case (true, true): Self.commentHoverDuration
        case (false, false): Self.visibleDuration
        case (false, true): Self.hoverDuration
        }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            let text = self.content.text
            self.hide()
            if isComment { self.onMissedComment?(text) }
        }
    }
}

@MainActor
@Observable
private final class BubbleContent {
    var text = ""
    var kind: ThoughtBubbleController.Kind = .notice
    var isBelow = false
    var size = ScreenBounds.bubbleMinimumSize

    var reminderID: UUID? {
        if case .reminder(let id) = kind { return id }
        return nil
    }
}

// A rounded cloud with two small circles trailing towards Vexi's head: down when the
// bubble is above Vexi, up when it has flipped below.
private struct ThoughtBubbleView: View {
    let content: BubbleContent
    let onOpen: () -> Void
    let onDismiss: () -> Void
    let onLessLikeThis: () -> Void
    let onReminder: (_ done: Bool) -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        VStack(spacing: 3) {
            if content.isBelow { trail.rotationEffect(.degrees(180)) }
            cloud
            if !content.isBelow { trail }
        }
        .frame(width: content.size.width, height: content.size.height,
               alignment: content.isBelow ? .top : .bottom)
        .onHover(perform: onHover)
    }

    private var cloud: some View {
        HStack(alignment: .top, spacing: 6) {
            Button(action: onOpen) {
                Text(content.text)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("VexiBubbleText")
            .accessibilityLabel(content.text)
            .help("Open the chat")
            VStack(spacing: 6) {
                if content.reminderID != nil {
                    Button("Done", systemImage: "checkmark", action: { onReminder(true) })
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.semibold))
                        .help("Done")
                        .accessibilityIdentifier("VexiBubbleReminderDone")
                    Button("Snooze 10 minutes", systemImage: "moon.zzz", action: { onReminder(false) })
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Snooze 10 minutes")
                        .accessibilityIdentifier("VexiBubbleReminderSnooze")
                } else {
                    Button("Dismiss", systemImage: "xmark", action: onDismiss)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("VexiBubbleDismiss")
                    if content.kind == .comment {
                        Button("Less like this", systemImage: "hand.thumbsdown", action: onLessLikeThis)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Less like this")
                            .accessibilityIdentifier("VexiBubbleLessLikeThis")
                }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // A solid dark background (27/10/2026), so the text is easy to read on any wallpaper.
        .background(Self.fill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        // Milestone 3c: a yellow-to-green border, like Vexi.
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Self.border, lineWidth: CharacterTheme.bubbleBorderWidth))
        // Light text and buttons on the dark fill, in light mode too.
        .environment(\.colorScheme, .dark)
    }

    private var trail: some View {
        VStack(spacing: 3) {
            Circle().fill(Self.fill)
                .overlay(Circle().strokeBorder(Self.border, lineWidth: CharacterTheme.bubbleBorderWidth))
                .frame(width: 12, height: 12)
            Circle().fill(Self.fill)
                .overlay(Circle().strokeBorder(Self.border, lineWidth: CharacterTheme.bubbleBorderWidth))
                .frame(width: 7, height: 7).offset(x: -6)
        }
        .accessibilityHidden(true)
    }

    private static let fill = Color.black
    private static let border = LinearGradient(colors: CharacterTheme.bubbleBorder.map(\.color),
                                               startPoint: .top, endPoint: .bottom)
}
