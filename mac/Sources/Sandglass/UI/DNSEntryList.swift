import SwiftUI

/// A short list of typed entries — domains or list addresses — with a field to add one and a
/// button to take each away. The DNS filter's blocked and allowed domains and its own lists all
/// use it; what an entry has to look like, and what adding or removing one means, is the
/// caller's.
struct DNSEntryList: View {
    let entries: [String]
    let placeholder: String
    /// Turns what was typed into the entry to keep, or nil when it is not one.
    let normalize: (String) -> String?
    /// Answers nil when the edit went through, or the sentence to show.
    let commit: ([String]) -> String?

    @State private var draft = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField(placeholder, text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                SecondaryPillButton(title: "Add", action: add)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ForEach(entries, id: \.self) { entry in
                HStack(spacing: 8) {
                    Text(entry)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button {
                        problem = commit(entries.filter { $0 != entry })
                    } label: {
                        Image(systemName: "minus.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(entry)")
                }
            }
            if let problem { SettingsStateRow(text: problem, tone: .warning) }
        }
        .padding(.vertical, 4)
    }

    private func add() {
        guard let value = normalize(draft) else {
            problem = "“\(draft)” is not something this list can hold."
            return
        }
        guard !entries.contains(value) else {
            draft = ""
            return
        }
        problem = commit(entries + [value])
        if problem == nil { draft = "" }
    }
}
