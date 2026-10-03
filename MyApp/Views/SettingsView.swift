import SwiftUI

struct SettingsView: View {
    var model: RecorderViewModel
    /// Shown from the drawer rather than as a sheet: no close button.
    var isRoot = false

    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.Key.transcriptionQuality) private var quality = TranscriptionQuality.accurate.rawValue
    @AppStorage(AppSettings.Key.audioRetentionDays) private var retentionDays = 7
    @AppStorage(AppSettings.Key.privateNotifications) private var privateNotifications = false
    @State private var hasRecoveryKey = true
    @State private var isShowingRecoveryKey = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Overnight model", selection: $quality) {
                        ForEach(TranscriptionQuality.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    NavigationLink("Vocabulary") {
                        GlossaryView()
                    }
                    NavigationLink("Voices") {
                        VoicesView(model: model)
                    }
                } header: {
                    Text("Transcription")
                } footer: {
                    Text(transcriptionFooter)
                }

                Section {
                    Picker("Keep raw audio", selection: $retentionDays) {
                        ForEach(AppSettings.retentionChoices, id: \.self) { days in
                            Text(days == 1 ? "1 day" : "\(days) days").tag(days)
                        }
                    }
                } header: {
                    Text("Audio")
                } footer: {
                    Text("Raw audio is deleted after this. Transcripts and commitments are always kept.")
                }

                Section {
                    LabeledContent(
                        "Network calls",
                        value: TranscriberProvider.isWhisperKitLinked ? "Model download only" : "None"
                    )
                    Toggle("Cloud processing", isOn: .constant(false))
                        .disabled(true)
                    LabeledContent("Encryption", value: Vault.shared.protection.rawValue)
                    Toggle("Private notifications", isOn: $privateNotifications)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text(privacyFooter)
                }

                Section {
                    LabeledContent("Recovery key", value: hasRecoveryKey ? "Set up" : "Not set up")
                    Button(hasRecoveryKey ? "Replace Recovery Key…" : "Create Recovery Key…") {
                        isShowingRecoveryKey = true
                    }
                } footer: {
                    Text("Opens your journal if Face ID can't, for example after Face ID is set up again. There's no passcode fallback.")
                }

                Section {
                    NavigationLink("Diagnostics") {
                        DiagnosticsView(model: model)
                    }
                }
            }
            .themedList()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(isRoot ? .large : .inline)
            .toolbar {
                if !isRoot {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                }
            }
            .modifier(RootChromeIfNeeded(isRoot: isRoot))
        }
        .tint(Theme.brandSolid)
        .sheet(isPresented: $isShowingRecoveryKey, onDismiss: { hasRecoveryKey = model.hasRecoveryKey }) {
            RecoveryKeySheet(model: model)
        }
        .onAppear { hasRecoveryKey = model.hasRecoveryKey }
    }

    private var transcriptionFooter: LocalizedStringKey {
        if TranscriberProvider.isWhisperKitLinked {
            return "Listening during the day always uses the small Hinglish model. The overnight pass re-transcribes the day with this one while the phone charges. Models download once over Wi-Fi."
        }
        return "Using Apple's speech recognition (English, India) until WhisperKit is added. It can't write romanized Hinglish."
    }

    private var privacyFooter: LocalizedStringKey {
        var text: LocalizedStringKey = "Nothing you say ever leaves the phone; the only download is the speech model, once, over Wi-Fi. Finished days are sealed so only your Face ID can open them. Turn on Stolen Device Protection in iOS Settings for an extra layer if your passcode is ever seen."
        if !model.isPreview && !AppLock.deviceHasPasscode {
            text = "This iPhone has no passcode, so the lock can't protect your journal. Set a passcode in iOS Settings."
        }
        return text
    }
}

private struct RootChromeIfNeeded: ViewModifier {
    let isRoot: Bool

    func body(content: Content) -> some View {
        if isRoot {
            content.rootScreenChrome()
        } else {
            content
        }
    }
}

#Preview {
    SettingsView(model: RecorderViewModel())
}
