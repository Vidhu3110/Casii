import SwiftUI

struct CommitmentsView: View {
    var model: RecorderViewModel

    @State private var selectedCommitment: Commitment?
    @State private var isDoneExpanded = false

    var body: some View {
        NavigationStack {
            List {
                if !model.suggestedCommitments.isEmpty {
                    Section {
                        ForEach(model.suggestedCommitments) { commitment in
                            Button {
                                selectedCommitment = commitment
                            } label: {
                                SuggestedCommitmentRow(
                                    commitment: commitment,
                                    saidAt: model.moment(for: commitment)?.startedAt
                                )
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    withAnimation { model.confirm(commitment) }
                                } label: {
                                    Label("Confirm", systemImage: "checkmark")
                                }
                                .tint(Theme.brandSolid)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    withAnimation { model.dismiss(commitment) }
                                } label: {
                                    Label("Dismiss", systemImage: "xmark")
                                }
                            }
                        }
                    } header: {
                        Text("Did you mean these?")
                    } footer: {
                        Text("Swipe right to confirm and set a reminder. Swipe left to dismiss.")
                    }
                }

                bucket("Today", commitments: todayItems)
                bucket("This Week", commitments: thisWeekItems)
                bucket("Later", commitments: laterItems)

                if !doneItems.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: $isDoneExpanded) {
                            ForEach(doneItems) { commitment in
                                confirmedRow(commitment)
                            }
                        } label: {
                            Text("Done · \(doneItems.count)")
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if isEmpty {
                    Text("Nothing promised yet.")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .themedList()
            .navigationTitle("Commitments")
            .rootScreenChrome()
            .sensoryFeedback(.success, trigger: model.confirmedCommitments.count)
            .sheet(item: $selectedCommitment) { commitment in
                CommitmentDetailSheet(
                    commitment: commitment,
                    model: model,
                    snippet: model.moment(for: commitment)?.displayText ?? commitment.text,
                    saidAt: model.moment(for: commitment)?.startedAt
                )
            }
        }
    }

    @ViewBuilder
    private func bucket(_ title: LocalizedStringKey, commitments: [Commitment]) -> some View {
        if !commitments.isEmpty {
            Section(title) {
                ForEach(commitments) { commitment in
                    confirmedRow(commitment)
                }
            }
        }
    }

    private func confirmedRow(_ commitment: Commitment) -> some View {
        ConfirmedCommitmentRow(
            commitment: commitment,
            onToggleDone: {
                withAnimation(.snappy) { model.toggleDone(commitment) }
            },
            onOpen: { selectedCommitment = commitment }
        )
    }

    private var isEmpty: Bool {
        model.suggestedCommitments.isEmpty && model.confirmedCommitments.isEmpty
    }

    private var activeItems: [Commitment] {
        model.confirmedCommitments
            .filter { $0.status == .confirmed }
            .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }
    }

    private var doneItems: [Commitment] {
        model.confirmedCommitments.filter { $0.status == .done }
    }

    private var todayItems: [Commitment] {
        activeItems.filter { $0.dueAt.map(Calendar.current.isDateInToday) ?? false }
    }

    private var thisWeekItems: [Commitment] {
        activeItems.filter { item in
            guard let due = item.dueAt, !Calendar.current.isDateInToday(due) else { return false }
            return Calendar.current.isDate(due, equalTo: .now, toGranularity: .weekOfYear)
        }
    }

    private var laterItems: [Commitment] {
        let shown = Set((todayItems + thisWeekItems).map(\.id))
        return activeItems.filter { !shown.contains($0.id) }
    }
}

// MARK: - Rows

private struct SuggestedCommitmentRow: View {
    let commitment: Commitment
    let saidAt: Date?

    private var details: String {
        var parts: [String] = []
        if let due = commitment.dueAt {
            let calendar = Calendar.current
            let day = calendar.isDateInToday(due) || calendar.isDateInTomorrow(due)
                ? due.relativeDayDescription.lowercased()
                : due.relativeDayDescription
            parts.append(String(localized: "Due \(day)"))
        }
        if let saidAt {
            parts.append(String(localized: "said at \(saidAt.formatted(date: .omitted, time: .shortened))"))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(commitment.text)
                .foregroundStyle(Theme.textPrimary)
            if !details.isEmpty {
                Text(details)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Swipe right to confirm, left to dismiss.")
    }
}

private struct ConfirmedCommitmentRow: View {
    let commitment: Commitment
    let onToggleDone: () -> Void
    let onOpen: () -> Void

    private var isDone: Bool { commitment.status == .done }

    var body: some View {
        HStack(spacing: 14) {
            Button(action: onToggleDone) {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isDone ? Theme.brandSolid : Theme.textSecondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isDone ? "Mark as not done" : "Mark as done")

            VStack(alignment: .leading, spacing: 2) {
                Text(commitment.text)
                    .foregroundStyle(isDone ? Theme.textSecondary : Theme.textPrimary)
                    .strikethrough(isDone)
                if let due = commitment.dueAt {
                    Text(Calendar.current.isDateInToday(due)
                         ? due.formatted(date: .omitted, time: .shortened)
                         : due.relativeDayDescription)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Show details", onOpen)
        }
        .padding(.vertical, 2)
        .opacity(isDone ? 0.7 : 1)
    }
}

// MARK: - Detail sheet

private struct CommitmentDetailSheet: View {
    @Environment(\.dismiss) private var dismiss

    let commitment: Commitment
    var model: RecorderViewModel
    let snippet: String
    let saidAt: Date?

    @State private var hasDueDate: Bool
    @State private var dueDate: Date

    init(commitment: Commitment, model: RecorderViewModel, snippet: String, saidAt: Date?) {
        self.commitment = commitment
        self.model = model
        self.snippet = snippet
        self.saidAt = saidAt
        _hasDueDate = State(initialValue: commitment.dueAt != nil)
        _dueDate = State(initialValue: commitment.dueAt ?? .now)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(commitment.text)
                        .font(.title3.weight(.semibold))
                }

                Section {
                    Text(highlightedSnippet)
                    if let saidAt {
                        Text("Said at \(saidAt.formatted(date: .omitted, time: .shortened)), \(saidAt.relativeDayDescription.lowercased())")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                    }
                } header: {
                    Text("What you said")
                }

                Section {
                    Toggle("Due date", isOn: $hasDueDate.animation())
                    if hasDueDate {
                        DatePicker("Due", selection: $dueDate, displayedComponents: [.date, .hourAndMinute])
                    }
                }

                Section {
                    if commitment.status == .suggested {
                        Button("Confirm and remind me") {
                            save()
                            model.confirm(commitment)
                            dismiss()
                        }
                        Button("Dismiss", role: .destructive) {
                            model.dismiss(commitment)
                            dismiss()
                        }
                    } else {
                        Button(commitment.status == .done ? "Mark as not done" : "Done") {
                            save()
                            model.toggleDone(commitment)
                            dismiss()
                        }
                        Button("Delete", role: .destructive) {
                            model.delete(commitment)
                            dismiss()
                        }
                    }
                }
            }
            .themedList()
            .navigationTitle("Commitment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        save()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        model.updateDueDate(commitment, to: hasDueDate ? dueDate : nil)
    }

    /// Highlights the sentence the commitment was taken from.
    private var highlightedSnippet: AttributedString {
        var attributed = AttributedString(snippet)
        guard let sentence = Self.sentence(in: snippet, matching: commitment.text),
              let range = attributed.range(of: sentence) else { return attributed }
        attributed[range].backgroundColor = Theme.brandSolid.opacity(0.22)
        return attributed
    }

    private static func sentence(in text: String, matching phrase: String) -> String? {
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { substring, _, _, _ in
            if let sentence = substring?.trimmingCharacters(in: .whitespaces), !sentence.isEmpty {
                sentences.append(sentence)
            }
        }
        let keywords = Set(
            phrase.lowercased()
                .split(whereSeparator: { !$0.isLetter })
                .map(String.init)
                .filter { $0.count > 3 }
        )
        func score(_ sentence: String) -> Int {
            keywords.filter { sentence.lowercased().contains($0) }.count
        }
        return sentences.max { score($0) < score($1) }
    }
}

#Preview("Commitments") {
    CommitmentsView(model: RecorderViewModel())
}

#Preview("Empty") {
    let model = RecorderViewModel()
    model.suggestedCommitments = []
    model.confirmedCommitments = []
    return CommitmentsView(model: model)
}
