import AppKit

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let companion: CompanionWindowController
    private var opacityItems: [NSMenuItem] = []
    private var clickThroughItem: NSMenuItem?

    // Set by the app delegate, which owns the chat, Settings and memory.
    var onTalkToVexi: (() -> Void)?
    // Milestone 9: opens the chat and starts listening; set by the app delegate.
    var onListen: (() -> Void)?
    var canListen: () -> Bool = { false }
    var onOpenSettings: (() -> Void)?
    var onOpenSettingsTab: ((SettingsTab) -> Void)?
    var onOpenSetupGuide: (() -> Void)?
    var memory: MemoryStore?
    var activity: ActivityMonitor?
    var comments: CommentEngine?
    var cloud: CloudAccount?
    var reminders: Reminders?
    // Milestone 11c: the Run Task submenu, rebuilt each time the menu opens.
    var tasksEnabled: () -> Bool = { false }
    var taskItems: () -> [TaskItem] = { [] }
    var onRunTask: ((TaskItem) -> Void)?
    var onOpenScriptsFolder: (() -> Void)?
    private let runTaskItem = NSMenuItem(title: "Run Task", action: nil, keyEquivalent: "")
    // Milestone 11d: shown only while keeping the Mac awake, refreshed each time the menu opens.
    var keepAwake: KeepAwake?
    private let awakeInfoItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var awakeStopItem: NSMenuItem?

    init(companion: CompanionWindowController) {
        self.companion = companion
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Nissling")
            button.toolTip = "Nissling — Show or hide your desktop companion"
            button.setAccessibilityLabel("Nissling")
        }
        let menu = NSMenu()
        addItem("Show Nissling", action: #selector(showVexi), to: menu)
        addItem("Hide Nissling", action: #selector(hideVexi), to: menu)
        addItem("Talk to Nissling", action: #selector(talkToVexi), to: menu)
        addItem("Listen", action: #selector(listen), to: menu)
        addItem("Learn From Chats", action: #selector(toggleLearning), to: menu)
        addItem("Use Local Model", action: #selector(useLocalModel), to: menu)
        menu.addItem(.separator())
        addItem("Watch My Work", action: #selector(toggleWatching), to: menu)
        addItem("Pause Watching", action: #selector(pauseWatching), to: menu)
        addItem("Resume Watching", action: #selector(resumeWatching), to: menu)
        addItem("Quiet for 1 Hour", action: #selector(quietForAnHour), to: menu)
        addItem("Quiet Until Tomorrow", action: #selector(quietUntilTomorrow), to: menu)
        addItem("Stop Being Quiet", action: #selector(stopBeingQuiet), to: menu)
        menu.addItem(.separator())

        let opacityMenu = NSMenu(title: "Opacity")
        for preset in VexiPreferences.opacityPresets {
            let item = addItem("\(Int((preset * 100).rounded()))%", action: #selector(selectOpacity(_:)), to: opacityMenu)
            item.representedObject = preset
            opacityItems.append(item)
        }
        let opacityItem = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)
        clickThroughItem = addItem("Click-Through", action: #selector(toggleClickThrough), to: menu)
        menu.addItem(.separator())
        addItem("Pause Animation", action: #selector(pauseAnimation), to: menu)
        addItem("Resume Animation", action: #selector(resumeAnimation), to: menu)
        addItem("Let Nissling Wander", action: #selector(toggleWander), to: menu)
        menu.addItem(.separator())
        runTaskItem.submenu = NSMenu(title: "Run Task")
        runTaskItem.isHidden = true
        menu.addItem(runTaskItem)
        awakeInfoItem.isEnabled = false
        awakeInfoItem.isHidden = true
        menu.addItem(awakeInfoItem)
        awakeStopItem = addItem("Stop Keeping Awake", action: #selector(stopKeepingAwake), to: menu)
        awakeStopItem?.isHidden = true
        addItem("Get Started…", action: #selector(openSetupGuide), to: menu)
        addItem("Reminders…", action: #selector(openReminders), to: menu)
        addItem("Settings…", action: #selector(openSettings), to: menu)
        menu.addItem(.separator())

        addItem("Quit Nissling", action: #selector(quitVexi), to: menu)
        menu.delegate = self
        statusItem.menu = menu
        updateMenuStates()
    }

    @discardableResult
    private func addItem(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func updateMenuStates() {
        for item in opacityItems {
            item.state = (item.representedObject as? Double) == companion.opacity ? .on : .off
        }
        clickThroughItem?.state = companion.isClickThroughEnabled ? .on : .off
    }

    // Show always makes Vexi interactive again, so click-through can never strand it.
    @objc private func showVexi() {
        companion.setClickThrough(false)
        companion.showCompanion()
        updateMenuStates()
    }

    @objc private func hideVexi() { companion.hideCompanion() }
    @objc private func talkToVexi() { onTalkToVexi?() }
    @objc private func listen() { onListen?() }
    @objc private func openSettings() { onOpenSettings?() }
    // Milestone 7c: the reminders are reviewed and deleted in Settings.
    @objc private func openSetupGuide() { onOpenSetupGuide?() }
    @objc private func openReminders() { onOpenSettingsTab?(.helpers) }

    @objc private func toggleLearning() {
        guard let memory else { return }
        memory.isLearningEnabled.toggle()
    }

    // Turns cloud chat off at once (Milestone 4c).
    @objc private func useLocalModel() { cloud?.setEnabled(false) }

    @objc private func toggleWatching() {
        guard let activity else { return }
        activity.isEnabled.toggle()
    }

    @objc private func quietForAnHour() { comments?.quiet(for: 60 * 60) }
    @objc private func quietUntilTomorrow() { comments?.quietUntilTomorrow() }
    @objc private func stopBeingQuiet() { comments?.stopBeingQuiet() }

    @objc private func pauseWatching() { activity?.pause() }
    @objc private func resumeWatching() { activity?.resume() }

    @objc private func selectOpacity(_ sender: NSMenuItem) {
        guard let opacity = sender.representedObject as? Double else { return }
        companion.setOpacity(opacity)
        updateMenuStates()
    }

    @objc private func toggleClickThrough() {
        companion.setClickThrough(!companion.isClickThroughEnabled)
        updateMenuStates()
    }

    @objc private func pauseAnimation() { companion.setAnimationPaused(true) }
    @objc private func resumeAnimation() { companion.setAnimationPaused(false) }
    @objc private func toggleWander() { companion.setWanderEnabled(!companion.isWanderEnabled) }

    @objc private func runTaskFromMenu(_ sender: NSMenuItem) {
        if let item = sender.representedObject as? TaskItem { onRunTask?(item) }
    }

    @objc private func stopKeepingAwake() { keepAwake?.stop() }

    @objc private func openScriptsFolder() { onOpenScriptsFolder?() }

    @objc private func quitVexi() { NSApp.terminate(nil) }
}

// Only the applicable one of Pause and Resume is enabled, which also shows the
// current state.
extension MenuBarController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(pauseAnimation):
            return !companion.isAnimationPaused
        case #selector(resumeAnimation):
            return companion.isAnimationPaused
        case #selector(toggleWander):
            // Ticked while Vexi may wander (Milestone 3b).
            menuItem.state = companion.isWanderEnabled ? .on : .off
            return true
        case #selector(toggleLearning):
            // Ticked while learning; available only once a memory folder is chosen.
            menuItem.state = memory?.isLearningActive == true ? .on : .off
            return memory?.isActive ?? false
        case #selector(listen):
            // Available only with "Let Vexi listen" switched on in Settings.
            return canListen()
        case #selector(useLocalModel):
            // Available only while cloud chat is on.
            return cloud?.isEnabled ?? false
        case #selector(toggleWatching):
            menuItem.state = activity?.isEnabled == true ? .on : .off
            return activity != nil
        case #selector(pauseWatching):
            return activity?.isWatching ?? false
        case #selector(resumeWatching):
            return activity.map { $0.isEnabled && $0.isPaused } ?? false
        case #selector(quietForAnHour), #selector(quietUntilTomorrow):
            return comments?.isEnabled ?? false
        case #selector(openReminders):
            menuItem.title = "Reminders (\(reminders?.upcoming.count ?? 0))…"
            return true
        case #selector(stopBeingQuiet):
            return comments.map { ($0.quietUntil ?? .distantPast) > Date() } ?? false
        default:
            return true
        }
    }
}

// Milestone 11c: Run Task is built fresh each time the menu opens, and hidden with tasks off.
extension MenuBarController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        let until = keepAwake?.until
        awakeInfoItem.isHidden = until == nil
        awakeStopItem?.isHidden = until == nil
        if let until { awakeInfoItem.title = "Keeping awake until \(ReminderParser.clock(until))" }
        guard let submenu = runTaskItem.submenu else { return }
        runTaskItem.isHidden = !tasksEnabled()
        guard !runTaskItem.isHidden else { return }
        submenu.removeAllItems()
        for task in taskItems() {
            let item = addItem(task.name, action: #selector(runTaskFromMenu(_:)), to: submenu)
            item.representedObject = task
        }
        if submenu.items.isEmpty {
            let none = NSMenuItem(title: "No scripts yet", action: nil, keyEquivalent: "")
            none.isEnabled = false
            submenu.addItem(none)
        }
        submenu.addItem(.separator())
        addItem("Open Scripts Folder", action: #selector(openScriptsFolder), to: submenu)
    }
}
