import SwiftUI

/// Names and terms the speech model should spell correctly. Each one is
/// passed to Whisper as a hint and used to fix near-miss spellings.
struct GlossaryView: View {
    @State private var terms = Glossary.terms
    @State private var newTerm = ""
    @FocusState private var isAdding: Bool

    var body: some View {
        Form {
            Section {
                ForEach(terms, id: \.self) { term in
                    Text(term)
                }
                .onDelete { offsets in
                    terms.remove(atOffsets: offsets)
                    save()
                }

                HStack {
                    TextField("Add a name or term", text: $newTerm)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .focused($isAdding)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(trimmedNewTerm.isEmpty)
                }
            } footer: {
                Text("People, companies and places you mention often. Spellings off by one or two letters are corrected for terms of five letters or more.")
            }
        }
        .themedList()
        .navigationTitle("Vocabulary")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            EditButton()
        }
    }

    private var trimmedNewTerm: String {
        newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func add() {
        let term = trimmedNewTerm
        guard !term.isEmpty, !terms.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) else {
            newTerm = ""
            return
        }
        terms.append(term)
        newTerm = ""
        save()
        isAdding = true
    }

    private func save() {
        Glossary.terms = terms
    }
}

#Preview {
    NavigationStack {
        GlossaryView()
    }
    .tint(Theme.brandSolid)
}
