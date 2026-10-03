import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Shows a freshly made recovery key. This is the only time it is visible;
/// the app keeps just its public half.
struct RecoveryKeyCard: View {
    let key: String

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(key.replacingOccurrences(of: "-", with: " "))
                .font(.system(.title3, design: .monospaced).weight(.medium))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Recovery key")
                .accessibilityValue(key.map(String.init).joined(separator: " "))

            Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc", action: copy)
                .buttonStyle(.bordered)
                    .tint(Theme.brandSolid)
                .contentTransition(.symbolEffect(.replace))
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
    }

    /// Kept off Universal Clipboard, and cleared after two minutes.
    private func copy() {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: key]],
            options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(120)]
        )
        withAnimation(.snappy) { copied = true }
    }
}

/// The Settings flow for creating or replacing the recovery key.
struct RecoveryKeySheet: View {
    var model: RecorderViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var key: String?
    @State private var hasSaved = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Write this down and keep it somewhere safe, away from your phone. It opens your journal if Face ID ever can't, for example after Face ID is set up again.")
                        .foregroundStyle(Theme.textSecondary)

                    RecoveryKeyCard(key: key ?? "····-····-····-····-····-····-····-····-····-····-····-····-····-····")
                        .redacted(reason: key == nil ? .placeholder : [])

                    Toggle("I've written it down", isOn: $hasSaved)
                        .tint(Theme.brandSolid)

                    Text("You won't be able to see this key again. Any earlier recovery key stops working.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(20)
            }
            .navigationTitle("Recovery Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(!hasSaved)
                }
            }
            .interactiveDismissDisabled(!hasSaved)
            .task {
                guard key == nil else { return }
                key = await model.makeRecoveryKey()
            }
        }
        .tint(Theme.brandSolid)
    }
}

/// Entered on the lock screen when Face ID can't open the journal.
struct RecoveryKeyEntryView: View {
    let replacesDeviceKey: Bool
    let onSubmit: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isWorking = false
    @State private var error: LocalizedStringKey?
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("XXXX-XXXX-…", text: $text, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .lineLimit(3...6)
                        .focused($isFocused)
                } footer: {
                    Text(error ?? footer)
                        .foregroundStyle(error == nil ? Theme.textSecondary : Theme.danger)
                }
            }
            .navigationTitle("Recovery Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isWorking ? "Unlocking…" : "Unlock", action: submit)
                        .disabled(isWorking || text.filter { $0.isLetter || $0.isNumber }.count < 56)
                }
            }
            .onAppear { isFocused = true }
        }
        .tint(Theme.brandSolid)
    }

    private var footer: LocalizedStringKey {
        replacesDeviceKey
            ? "Face ID changed on this iPhone, so your journal's key was reset. Your recovery key opens it and sets it up again with the new Face ID."
            : "The key you wrote down when you set up the app. Spaces and dashes don't matter."
    }

    private func submit() {
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await onSubmit(text)
                dismiss()
            } catch VaultError.invalidRecoveryKey {
                error = "That doesn't look like a recovery key. Check for typos."
            } catch VaultError.wrongRecoveryKey {
                error = "That key is valid, but it isn't this journal's."
            } catch {
                self.error = "Couldn't open your journal with this key."
            }
        }
    }
}

#Preview("Card") {
    RecoveryKeyCard(key: RecoveryKey.generate().displayString)
        .padding()
}

#Preview("Entry") {
    RecoveryKeyEntryView(replacesDeviceKey: true) { _ in }
}
