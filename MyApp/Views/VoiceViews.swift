import SwiftUI

/// Records about 30 seconds of someone reading, and stores their voice.
/// Used in onboarding (the owner, "You") and from Settings (anyone else).
struct VoiceEnrollmentView: View {
    var model: RecorderViewModel
    let isOwner: Bool
    var onFinished: () -> Void

    @State private var recorder = EnrollmentRecorder()
    @State private var name = ""
    @State private var isSaving = false
    @State private var error: String?
    @State private var saved = false

    static let readingPrompt = """
    Aaj ka din kaafi busy tha. Subah maine emails check kiye, phir team ke saath ek lambi meeting hui. \
    I promised to send the report by Friday, aur shaam ko groceries bhi leni hain. \
    The weather was pleasant, so I took a short walk after lunch. Kal subah jaldi uthna hai, \
    because there is a call at nine. Sunday ko family ke saath dinner ka plan hai.
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !isOwner {
                TextField("Their name, e.g. Papa", text: $name)
                    .textInputAutocapitalization(.words)
                    .padding(14)
                    .background(Theme.surface, in: .rect(cornerRadius: 14))
                    .disabled(recorder.phase == .recording)
            }

            Text(isOwner ? "Read this aloud in your normal voice:" : "Ask them to read this aloud in their normal voice:")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)

            ScrollView {
                Text(Self.readingPrompt)
                    .font(.title3)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .padding(16)
            .background(Theme.surface, in: .rect(cornerRadius: 18))

            status

            Button(action: primaryAction) {
                Text(buttonTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.brand)
            .disabled(isSaving || saved || (!isOwner && trimmedName.isEmpty && recorder.phase != .recording))
        }
        .onDisappear {
            if recorder.phase == .recording { recorder.cancel() }
            model.resumeListeningAfterEnrollment()
        }
        .onChange(of: recorder.phase) { _, phase in
            if phase == .finished { save() }
        }
        .sensoryFeedback(.success, trigger: saved)
    }

    @ViewBuilder
    private var status: some View {
        switch recorder.phase {
        case .recording:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    LiveWaveform(isActive: true, level: recorder.level)
                    Text("\(Int(max(0, recorder.duration - recorder.elapsed)))s left")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                }
                ProgressView(value: recorder.progress)
                    .tint(Theme.brandSolid)
            }
        case .failed(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(Theme.danger)
        default:
            if isSaving {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Learning the voice…")
                        .foregroundStyle(Theme.textSecondary)
                }
            } else if saved {
                Label(isOwner ? "Your voice is saved." : "\(trimmedName)'s voice is saved.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.brandSolid)
            } else if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            } else {
                Text("About 30 seconds. Recordings stay on this iPhone and only a voice signature is kept.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var buttonTitle: LocalizedStringKey {
        switch recorder.phase {
        case .recording: "Finish early"
        default: saved ? "Saved" : (error == nil ? "Start recording" : "Try again")
        }
    }

    private func primaryAction() {
        if recorder.phase == .recording {
            recorder.finish()
            return
        }
        error = nil
        model.suspendListeningForEnrollment()
        Task { await recorder.start() }
    }

    private func save() {
        isSaving = true
        let samples = recorder.samples
        Task {
            defer { isSaving = false }
            do {
                try await model.enrollVoice(name: isOwner ? "You" : trimmedName, isOwner: isOwner, samples: samples)
                saved = true
                model.resumeListeningAfterEnrollment()
                try? await Task.sleep(for: .milliseconds(700))
                onFinished()
            } catch {
                self.error = error.localizedDescription
                recorder.cancel()
            }
        }
    }
}

/// Settings → Voices: everyone the app can recognize.
struct VoicesView: View {
    var model: RecorderViewModel

    @State private var enrolling: EnrollmentTarget?
    @State private var renaming: SpeakerProfile?
    @State private var newName = ""

    private enum EnrollmentTarget: Identifiable {
        case owner, member
        var id: Int { self == .owner ? 0 : 1 }
    }

    var body: some View {
        List {
            Section {
                ForEach(model.profiles) { profile in
                    Button {
                        guard !profile.isOwner else { return }
                        newName = profile.name
                        renaming = profile
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.displayName)
                                    .foregroundStyle(profile.isOwner ? Theme.brandSolid : Theme.textPrimary)
                                Text("\(profile.sampleCount) samples")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            if profile.isOwner {
                                Text("Owner")
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    for index in offsets { model.deleteSpeaker(model.profiles[index]) }
                }
            } footer: {
                Text("Lines from people not listed here show as Unknown. Tap \"Who was this?\" on one to teach the app; each correction makes it better at recognizing that voice.")
            }

            Section {
                if !model.hasOwnerVoice {
                    Button("Set up your voice") { enrolling = .owner }
                } else {
                    Button("Re-record your voice") { enrolling = .owner }
                }
                Button("Add a voice") { enrolling = .member }
            }
        }
        .themedList()
        .navigationTitle("Voices")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .sheet(item: $enrolling) { target in
            NavigationStack {
                ScrollView {
                    VoiceEnrollmentView(model: model, isOwner: target == .owner) {
                        enrolling = nil
                    }
                    .padding(20)
                }
                .navigationTitle(target == .owner ? "Your voice" : "Add a voice")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel) { enrolling = nil }
                    }
                }
            }
            .tint(Theme.brandSolid)
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") {
                if let renaming { model.renameSpeaker(renaming, to: newName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }
}

/// "Who was this?" for an Unknown line: pick a known voice or name a new one.
struct SpeakerAssignSheet: View {
    var model: RecorderViewModel
    let segmentID: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.profiles) { profile in
                        Button(profile.displayName) { assign(.existing(profile.id)) }
                            .foregroundStyle(profile.isOwner ? Theme.brandSolid : Theme.textPrimary)
                    }
                } header: {
                    Text("Someone you've added")
                }

                Section {
                    HStack {
                        TextField("Name", text: $newName)
                            .textInputAutocapitalization(.words)
                            .onSubmit(addNew)
                        Button("Add", action: addNew)
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("Someone new")
                } footer: {
                    Text(error ?? "Other Unknown lines from today that sound like them are relabelled too.")
                        .foregroundStyle(error == nil ? Theme.textSecondary : Theme.danger)
                }
            }
            .disabled(isSaving)
            .themedList()
            .navigationTitle("Who was this?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
            }
        }
        .tint(Theme.brandSolid)
        .presentationDetents([.medium, .large])
    }

    private func addNew() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        assign(.new(name: name))
    }

    private func assign(_ target: SpeakerRegistry.AssignmentTarget) {
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await model.assignSpeaker(segment: segmentID, to: target)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

#Preview("Voices") {
    NavigationStack {
        VoicesView(model: RecorderViewModel(simulatesAudio: false))
    }
    .tint(Theme.brandSolid)
}

#Preview("Enroll") {
    VoiceEnrollmentView(model: RecorderViewModel(simulatesAudio: false), isOwner: false) {}
        .padding()
}
