import AppKit
import SwiftUI

// The Chat tab of Settings.
struct SettingsChatTab: View {
    @Bindable var model: SettingsModel
    @Bindable var memory: MemoryStore
    @Bindable var cloud: CloudAccount
    @Bindable var session: ChatSession
    let cloudModels: CloudModelList
    @State var search = ""
    @State var newKey = ""
    @State var keyError: String?
    @State var modelSearch = ""
    @State var showingCloudDisclosure = false
    @State var confirmingResetSpend = false

    var body: some View {
        Form {
            modelSection
            cloudSection
            webLookupSection
            listenSection
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, minHeight: 420)
        .alert("Send chats to a cloud model?", isPresented: $showingCloudDisclosure) {
            Button("I Understand, Turn On") {
                cloud.acceptDisclosure()
                cloud.setEnabled(true)
            }
            .accessibilityIdentifier("VexiCloudAcceptDisclosure")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("VexiCloudCancelDisclosure")
        } message: {
            Text(Self.cloudDisclosure)
        }
        .alert("Reset this month's spend?", isPresented: $confirmingResetSpend) {
            Button("Reset Spend", role: .destructive) { cloud.resetSpend() }
                .accessibilityIdentifier("VexiCloudConfirmResetSpend")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nissling's running total goes back to £0.00. Your real spend is on OpenRouter's activity page.")
        }
    }

    static let cloudDisclosure = """
    When on, each chat message is sent over the internet to OpenRouter (openrouter.ai), which passes it to the chosen model's provider. Sent: your messages and the recent conversation, Nissling's personality prompt (which includes the name you give your companion), and any facts from a web lookup. Memories never go to the cloud. Never sent: window titles, apps or activity, comments, the diagnostics log or your memory folder. Memory learning and comments stay on your local model. Spending is limited by your caps.
    """

    private var modelSection: some View {
        Section("Model") {
            Picker("Ollama model", selection: $model.selectedModel) {
                Text("Automatic (first installed)").tag("")
                ForEach(model.installedModels, id: \.self) { name in
                    Text(name).tag(name)
                }
                // Keep a saved choice visible even if it's no longer installed.
                if !model.selectedModel.isEmpty, !model.installedModels.contains(model.selectedModel) {
                    Text("\(model.selectedModel) (not installed)").tag(model.selectedModel)
                }
            }
            .accessibilityIdentifier("VexiSettingsModel")
            Picker("Learning model", selection: $model.learningModel) {
                Text("Same as chat").tag("")
                ForEach(model.installedModels, id: \.self) { name in
                    Text(name).tag(name)
                }
                if !model.learningModel.isEmpty, !model.installedModels.contains(model.learningModel) {
                    Text("\(model.learningModel) (not installed)").tag(model.learningModel)
                }
            }
            .accessibilityIdentifier("VexiSettingsLearningModel")
            HStack {
                if model.isLoading {
                    ProgressView().controlSize(.small)
                } else if let error = model.loadError {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("VexiSettingsModelError")
                }
                Spacer()
                Button("Refresh") { Task { await model.refreshModels() } }
                    .accessibilityIdentifier("VexiSettingsRefresh")
            }
        }
    }

    private var webLookupSection: some View {
        Section("Web Lookup") {
            Toggle("Look things up on the web", isOn: $model.isWebLookupEnabled)
                .accessibilityIdentifier("VexiSettingsWebLookup")
            Text("Off by default. When on, a direct question can make Nissling fetch facts from a few public sites — Wikipedia, Open-Meteo (weather) and Hacker News (tech news). Only your question is sent, Nissling shows which site it's contacting, and nothing else leaves your Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var cloudToggle: Binding<Bool> {
        Binding(
            get: { cloud.isEnabled },
            set: { on in
                if on, !cloud.hasConsent { showingCloudDisclosure = true } else { cloud.setEnabled(on) }
            }
        )
    }

    private var cloudModelSelection: Binding<String> {
        Binding(
            get: { cloud.model ?? "" },
            set: { id in cloud.choose(cloudModels.models.first { $0.id == id }) }
        )
    }

    private func modelLabel(_ model: CloudModel) -> String {
        let rate = cloud.gbpPerUSD
        let input = CloudSpend.perMillion(model.pricing.promptUSDPerToken, rate: rate)
        let output = CloudSpend.perMillion(model.pricing.completionUSDPerToken, rate: rate)
        return "\(model.name) — \(input) in / \(output) out per million tokens"
    }

    private var cloudSection: some View {
        Section("Cloud Model") {
            Toggle("Use a cloud model for chat", isOn: cloudToggle)
                .disabled(!cloud.isEnabled && cloud.blocker != nil)
                .accessibilityIdentifier("VexiCloudToggle")
            if let blocker = cloud.blocker {
                Text(blocker.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiCloudBlocker")
            }
            Text("Off by default. Only the chat can use the cloud; learning and comments always stay on your local model. Nissling never switches model on its own.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if cloud.hasKey {
                LabeledContent("OpenRouter key") {
                    HStack {
                        Text("Saved in the Keychain")
                            .fixedSize() // Critique fix 6: never cut to "Saved in the Keyc…".
                            .accessibilityIdentifier("VexiCloudKeySaved")
                        Button("Remove Key") { cloud.removeKey() }
                            .accessibilityIdentifier("VexiCloudRemoveKey")
                    }
                }
            } else {
                HStack {
                    SecureField("OpenRouter API key", text: $newKey)
                        .onSubmit(saveKey)
                        .accessibilityIdentifier("VexiCloudKeyField")
                    Button("Save", action: saveKey)
                        .disabled(newKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("VexiCloudSaveKey")
                }
                if let keyError {
                    Text(keyError).font(.callout).foregroundStyle(.red)
                }
            }
            TextField("Search models", text: $modelSearch)
                .accessibilityIdentifier("VexiCloudModelSearch")
            Picker("Cloud model", selection: cloudModelSelection) {
                Text("None").tag("")
                ForEach(cloudModels.filtered(modelSearch)) { model in
                    Text(modelLabel(model)).tag(model.id)
                }
                // Keep the saved choice visible when it isn't in the list or the search.
                if let id = cloud.model, !cloudModels.filtered(modelSearch).contains(where: { $0.id == id }) {
                    Text(cloud.displayModel).tag(id)
                }
            }
            .accessibilityIdentifier("VexiCloudModel")
            HStack {
                if cloudModels.isLoading {
                    ProgressView().controlSize(.small)
                } else if let error = cloudModels.loadError {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("VexiCloudModelError")
                }
                Spacer()
                Button("Refresh") { Task { await cloudModels.refresh() } }
                    .disabled(!cloud.hasKey)
                    .accessibilityIdentifier("VexiCloudRefresh")
            }
            Toggle("Ask providers not to keep or train on my chats", isOn: $cloud.deniesTraining)
                .accessibilityIdentifier("VexiCloudDenyTraining")
            AmountField(title: "GBP per US dollar", identifier: "VexiCloudRate", example: "for example 0.79", value: $cloud.gbpPerUSD)
            AmountField(title: "Monthly cap (£)", identifier: "VexiCloudMonthlyCap", example: "for example 5", value: $cloud.monthlyCapGBP)
            AmountField(title: "Per-message cap (£)", identifier: "VexiCloudMessageCap", example: "for example 0.05", value: $cloud.messageCapGBP)
            LabeledContent("Spent this month") {
                Text(CloudSpend.pounds(cloud.spentThisMonthGBP)).accessibilityIdentifier("VexiCloudSpent")
            }
            if let last = cloud.lastReplyGBP {
                LabeledContent("Last reply") {
                    Text(CloudSpend.pounds(last)).accessibilityIdentifier("VexiCloudLastReply")
                }
            }
            Button("Reset Spend…") { confirmingResetSpend = true }
                .accessibilityIdentifier("VexiCloudResetSpend")
            Text("Before sending, Nissling works out the most a message could cost and refuses it if that would pass either cap. Costs are converted at your rate, so Nissling's total is an estimate; OpenRouter's activity page is the truth. For extra safety, also set a credit limit on the key at openrouter.ai.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func saveKey() {
        if cloud.saveKey(newKey) {
            newKey = ""
            keyError = nil
            Task { await cloudModels.refresh() }
        } else {
            keyError = "Nissling couldn't save the key in the Keychain."
        }
    }

    // Milestone 9: press-to-listen, microphone only, on the Mac.
    private var listenSection: some View {
        Section("Listening") {
            Toggle("Let Nissling listen when I press Listen", isOn: $session.listenSwitch)
                .accessibilityIdentifier("VexiListenToggle")
            Text("Off by default. When on, a Listen button appears in the chat (and Listen in the menu). Nissling uses the microphone only after you press it, until you press Stop or for 2 minutes at most, with a red mic badge on Nissling and macOS's orange microphone dot. Speech is turned into text on this Mac only; if the Mac can't do that on the device, Nissling refuses rather than sending your voice to Apple. No audio is kept. The words go into the text field for you to check and send. macOS asks for Microphone and Speech Recognition permission the first time.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

// A money or rate field that saves as you type, without needing Return. Each keystroke
// that makes a positive number saves it; an empty field clears the value; anything else
// (such as "0." part-way through typing) leaves the saved value alone and says so.
private struct AmountField: View {
    let title: String
    let identifier: String
    let example: String
    @Binding var value: Double?
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField(title, text: $text, prompt: Text(example))
                .accessibilityIdentifier(identifier)
                .onAppear { text = value.map { $0.formatted(.number.grouping(.never)) } ?? "" }
                .onChange(of: text) {
                    let trimmed = text.trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty {
                        value = nil
                    } else if let amount = CloudSpend.parseAmount(trimmed), amount != value {
                        value = amount
                    }
                }
            if !text.trimmingCharacters(in: .whitespaces).isEmpty, CloudSpend.parseAmount(text) == nil {
                Text("Enter a number above zero.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}
