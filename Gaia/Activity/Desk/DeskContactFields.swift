import GaiaSDK
import SwiftUI

struct DeskAdditionalAddresses: View {
    @Binding var input: DeskInput

    var body: some View {
        let count = input.otherEmails?.count ?? 0
        ForEach(0..<count, id: \.self) { index in
            HStack {
                TextField("Additional email \(index + 1)", text: address(at: index))
                    .deskEmail()
                    .accessibilityIdentifier("desk.extraEmail.\(index)")
                Button("Remove email \(index + 1)", systemImage: "minus.circle", role: .destructive) {
                    guard var entries = input.otherEmails, entries.indices.contains(index) else { return }
                    entries.remove(at: index)
                    input.otherEmails = entries.isEmpty ? nil : entries
                }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
            }
        }
        if count < (input.provider == .microsoft ? 2 : 9) {
            Button("Add another email", systemImage: "plus.circle") {
                input.otherEmails = (input.otherEmails ?? []) + [""]
            }
            .accessibilityIdentifier("desk.addEmail")
        }
    }

    private func address(at index: Int) -> Binding<String> {
        Binding {
            guard let entries = input.otherEmails, entries.indices.contains(index) else { return "" }
            return entries[index]
        } set: { address in
            guard input.otherEmails?.indices.contains(index) == true else { return }
            input.otherEmails?[index] = address
        }
    }
}

/// Store a civil date without converting the user's selected day through UTC.
struct DeskContactDate: View {
    @Binding var value: String?

    private var formatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    var body: some View {
        if value == nil {
            Button("Add important date", systemImage: "calendar.badge.plus") {
                value = formatter.string(from: Date())
            }
            .accessibilityIdentifier("desk.addDate")
        } else {
            DatePicker("Important date", selection: Binding(
                get: { value.flatMap(formatter.date(from:)) ?? Date() },
                set: { value = formatter.string(from: $0) }
            ), displayedComponents: .date)
            Button("Remove date", role: .destructive) { value = nil }
        }
    }
}
