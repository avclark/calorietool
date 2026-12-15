import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var role: Role = .tracked
    @State private var calorieTarget = ""
    @State private var proteinTarget = ""
    @State private var dayStart = Date()
    @State private var dayEnd = Date()
    @State private var loaded = false
    @State private var isSaving = false

    /// The pickers work on times of day only, so they run on a fixed UTC day.
    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private static func date(fromMinutes minutes: Int) -> Date {
        utc.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: minutes / 60, minute: minutes % 60)) ?? Date()
    }

    private static func minutes(from date: Date) -> Int {
        let c = utc.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    private var calories: Int? { Int(calorieTarget).flatMap { $0 > 0 ? $0 : nil } }
    private var protein: Int? { Int(proteinTarget).flatMap { $0 > 0 ? $0 : nil } }
    private var proteinIsValid: Bool { proteinTarget.isEmpty || protein != nil }
    /// Checkpoints start 4 hours in and end 2 hours before the end.
    private var windowIsValid: Bool { Self.minutes(from: dayEnd) - Self.minutes(from: dayStart) >= 6 * 60 }
    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && calories != nil && proteinIsValid && windowIsValid && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("You") {
                    TextField("Your name", text: $name)
                    Picker("Role", selection: $role) {
                        ForEach(Role.allCases) { role in
                            Text(role.label).tag(role)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section {
                    LabeledContent("Calories") {
                        HStack(spacing: 4) {
                            TextField("2000", text: $calorieTarget)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                            Text("kcal").foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("Protein") {
                        HStack(spacing: 4) {
                            TextField("None", text: $proteinTarget)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                            Text("g").foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Daily target")
                } footer: {
                    Text("The calorie target is a minimum to reach, not a limit. Leave protein empty for no protein target. Both phones share these.")
                }

                Section {
                    DatePicker("Day starts", selection: $dayStart, displayedComponents: .hourAndMinute)
                    DatePicker("Day ends", selection: $dayEnd, displayedComponents: .hourAndMinute)
                } header: {
                    Text("Day window")
                } footer: {
                    Text(windowIsValid
                        ? "Pace runs in a straight line from the start of the day to the end."
                        : "The day needs to be at least 6 hours long.")
                }
                .environment(\.timeZone, TimeZone(identifier: "UTC")!)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard !loaded, let member = store.member, let household = store.household, let clock = store.clock else { return }
        loaded = true
        name = member.displayName
        role = member.role
        calorieTarget = String(household.calorieTarget)
        proteinTarget = household.proteinTargetG.map(String.init) ?? ""
        dayStart = Self.date(fromMinutes: clock.dayStartMinutes)
        dayEnd = Self.date(fromMinutes: clock.dayEndMinutes)
    }

    private func save() {
        guard let calories else { return }
        isSaving = true
        let edit = AppStore.SettingsEdit(
            displayName: name,
            role: role,
            calorieTarget: calories,
            proteinTargetG: protein,
            dayStartMinutes: Self.minutes(from: dayStart),
            dayEndMinutes: Self.minutes(from: dayEnd)
        )
        Task {
            if await store.save(edit) { dismiss() }
            isSaving = false
        }
    }
}
