import SwiftUI

/// Edit the description, the numbers or the time, or delete the entry.
struct EntryEditView: View {
    let entry: Entry

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var description: String
    @State private var eatenAt: Date
    @State private var calories: String
    @State private var protein: String
    @State private var carbs: String
    @State private var fat: String
    @State private var confirmDelete = false

    init(entry: Entry) {
        self.entry = entry
        _description = State(initialValue: entry.description == photoPlaceholder && entry.status != .ready ? "" : entry.description)
        _eatenAt = State(initialValue: entry.eatenAt)
        _calories = State(initialValue: entry.calories.map(String.init) ?? "")
        _protein = State(initialValue: Self.text(entry.proteinG))
        _carbs = State(initialValue: Self.text(entry.carbsG))
        _fat = State(initialValue: Self.text(entry.fatG))
    }

    private static func text(_ value: Double?) -> String {
        guard let value else { return "" }
        return value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    private static func number(_ text: String) -> Double {
        max(0, Double(text.replacingOccurrences(of: ",", with: ".")) ?? 0)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(1...4)
                    DatePicker("Time", selection: $eatenAt, displayedComponents: .hourAndMinute)
                        .environment(\.timeZone, store.clock?.timeZone ?? .current)
                }

                Section {
                    numberRow("Calories", unit: "kcal", text: $calories, decimal: false)
                    numberRow("Protein", unit: "g", text: $protein, decimal: true)
                    numberRow("Carbs", unit: "g", text: $carbs, decimal: true)
                    numberRow("Fat", unit: "g", text: $fat, decimal: true)
                } footer: {
                    Text(entry.editedManually
                        ? "These numbers were entered by hand, so they stay as they are when the description changes."
                        : "Changing the description estimates again. Numbers you change here by hand are kept as they are.")
                }

                if !entry.items.isEmpty, !entry.editedManually {
                    Section("Estimate") {
                        ForEach(entry.items, id: \.self) { item in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                    if let quantity = item.quantity, !quantity.isEmpty {
                                        Text(quantity).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text("\(Int((item.calories ?? 0).rounded()).groupedText) kcal")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }

                Section {
                    Button("Delete Entry", role: .destructive) { confirmDelete = true }
                }
            }
            .navigationTitle("Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .confirmationDialog("Delete this entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    Task { await store.delete(entry) }
                    dismiss()
                }
            }
        }
    }

    private func numberRow(_ label: String, unit: String, text: Binding<String>, decimal: Bool) -> some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                TextField("0", text: text)
                    .keyboardType(decimal ? .decimalPad : .numberPad)
                    .multilineTextAlignment(.trailing)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let edit = AppStore.EntryEdit(
            description: trimmed.isEmpty ? entry.description : trimmed,
            eatenAt: eatenAt,
            calories: Int(Self.number(calories).rounded()),
            proteinG: Self.number(protein),
            carbsG: Self.number(carbs),
            fatG: Self.number(fat)
        )
        Task { await store.save(edit, for: entry) }
        dismiss()
    }
}
