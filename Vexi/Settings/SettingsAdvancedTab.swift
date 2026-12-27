import AppKit
import SwiftUI

// The Advanced tab of Settings.
struct SettingsAdvancedTab: View {
    @Bindable var model: SettingsModel
    @Bindable var activity: ActivityMonitor

    var body: some View {
        Form {
            settingsFileSection
            diagnosticsSection
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, minHeight: 420)
    }

    // Export and import of Vexi's own settings as a property list (Milestone 11e).
    private var settingsFileSection: some View {
        Section("Settings File") {
            HStack {
                Button("Export Settings…") { model.exportSettingsFile() }
                    .accessibilityIdentifier("VexiExportSettings")
                Button("Import Settings…") { model.importSettingsFile() }
                    .accessibilityIdentifier("VexiImportSettings")
            }
            if !model.settingsFileStatus.isEmpty {
                Text(model.settingsFileStatus)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiSettingsFileStatus")
            }
        }
    }

    // What awareness decided and why, newest first. No window titles are kept.
    private var diagnosticsSection: some View {
        Section("Diagnostics (\(activity.diagnostics.lines.count))") {
            if activity.diagnostics.lines.isEmpty {
                Text("Nothing logged yet.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiDiagnosticsEmpty")
            }
            ForEach(activity.diagnostics.lines.suffix(30).reversed()) { line in
                Text("\(line.time.formatted(date: .omitted, time: .standard))  \(line.text)")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("VexiDiagnosticsLine")
            }
            HStack {
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        activity.diagnostics.text { $0.formatted(date: .omitted, time: .standard) }, forType: .string)
                }
                .disabled(activity.diagnostics.lines.isEmpty)
                .accessibilityIdentifier("VexiDiagnosticsCopy")
                Button("Clear") { activity.clearDiagnostics() }
                    .disabled(activity.diagnostics.lines.isEmpty)
                    .accessibilityIdentifier("VexiDiagnosticsClear")
            }
            Text("What Nissling's watching decided and why, kept in memory only. Window titles are never logged, only their length. Copy Log puts it on the clipboard so you can paste it to Claude Code.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}
