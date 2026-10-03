import SwiftUI

struct DayDetailView: View {
    let day: DailySummary
    var model: RecorderViewModel

    @State private var showsAllCommitments = false

    var body: some View {
        let moments = model.moments(on: day.date)
        let commitments = model.commitments(on: day.date)

        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                Text(day.summaryText)
                    .font(.title3)
                    .fixedSize(horizontal: false, vertical: true)

                if !commitments.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Commitments")
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            if commitments.count > 3 {
                                Button("See all") { showsAllCommitments = true }
                                    .font(.subheadline)
                            }
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(commitments.prefix(3)) { commitment in
                                DayCommitmentRow(commitment: commitment)
                            }
                        }
                    }
                }

                if !moments.isEmpty {
                    MomentTimelineList(
                        moments: moments,
                        hasCommitment: { moment in commitments.contains { $0.transcriptId == moment.id } }
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 40)
        }
        .themedScreen()
        .navigationTitle(day.date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
        .sheet(isPresented: $showsAllCommitments) {
            NavigationStack {
                List(commitments) { commitment in
                    DayCommitmentRow(commitment: commitment)
                }
                .navigationTitle("Commitments")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { showsAllCommitments = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

private struct DayCommitmentRow: View {
    let commitment: Commitment

    private var isDone: Bool { commitment.status == .done }

    var body: some View {
        Label {
            Text(commitment.text)
                .foregroundStyle(isDone ? Theme.textSecondary : Theme.textPrimary)
                .strikethrough(isDone)
        } icon: {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isDone ? Theme.brandSolid : Theme.textSecondary)
        }
        .accessibilityValue(isDone ? "Done" : "Not done")
    }
}

#Preview {
    NavigationStack {
        DayDetailView(day: RecorderViewModel.mockDays[0], model: RecorderViewModel())
    }
}
