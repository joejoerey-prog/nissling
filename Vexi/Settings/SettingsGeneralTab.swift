import AppKit
import SwiftUI

// The General tab of Settings.
struct SettingsGeneralTab: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            generalSection
            personalitySection
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, minHeight: 420)
    }

    private var generalSection: some View {
        Section("General") {
            LabeledContent("Version") {
                Text(model.version).accessibilityIdentifier("VexiSettingsVersion")
            }
            // Opens the browser; the app makes no request of its own.
            Button("Check for updates") {
                NSWorkspace.shared.open(URL(string: "https://github.com/joejoerey-prog/nissling/releases")!)
            }
            .accessibilityIdentifier("VexiSettingsCheckForUpdates")
            // Critique fix 5: the tiles sit centred under their label, not pushed to the trailing edge.
            VStack(alignment: .leading, spacing: 8) {
                Text("Look")
                LookPickerView(selected: model.characterLook, identifierPrefix: "VexiSettingsLook",
                               onChoose: { model.chooseLook($0) })
                    .frame(maxWidth: .infinity)
            }
            // Critique fix 6: the Egg art holds an AppKit glass view, and the form aligned the row
            // to that view's baseline, which left an empty band above "Look".
            .alignmentGuide(.firstTextBaseline) { $0[.top] }
            LabeledContent("Name") {
                // The form shows a field's title beside it, so "Nissling" is the placeholder instead.
                TextField("Name", text: $model.companionNameDraft, prompt: Text("Nissling"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 200)
                    .onSubmit { model.commitCompanionName() }
                    .accessibilityIdentifier("VexiSettingsName")
            }
            if let problem = model.companionNameProblem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("VexiSettingsNameProblem")
            } else {
                Text("What you call the companion. Leave it empty for Nissling. The app stays called Nissling.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Toggle("Open Nissling at login", isOn: Binding(
                get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }
            ))
            .accessibilityIdentifier("VexiSettingsOpenAtLogin")
            Toggle("Let Nissling wander", isOn: $model.isWanderEnabled)
                .accessibilityIdentifier("VexiSettingsWander")
            if let error = model.loginItemError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("VexiSettingsOpenAtLoginError")
            }
        }
    }

    private enum Tone { case plain, mild, rude }

    private var toneBinding: Binding<Tone> {
        Binding(
            get: { !model.isPersonalityEnabled ? .plain : model.isCleanLanguage ? .mild : .rude },
            set: { tone in
                model.isPersonalityEnabled = tone != .plain
                if tone != .plain { model.isCleanLanguage = tone == .mild }
            })
    }

    private var personalitySection: some View {
        Section("Personality") {
            Picker("Tone", selection: toneBinding) {
                Text("Plain").tag(Tone.plain)
                Text("Mild").tag(Tone.mild)
                Text("Rude").tag(Tone.rude)
            }
            .accessibilityIdentifier("VexiSettingsPersonality")
            Text("Plain: no sarcasm. Mild: sarcastic, no swearing. Rude: sarcastic, swearing allowed. A model can still slip, because a prompt is not a guarantee. Nissling stays truthful and asks when it isn't sure.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}
