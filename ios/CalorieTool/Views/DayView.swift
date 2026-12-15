import SwiftUI

/// One day of the log. Today and past days share this layout; past days
/// stay fully editable.
struct DayView: View {
    /// A fixed past day, or nil to follow today.
    let day: DayKey?

    @Environment(AppStore.self) private var store
    @State private var editing: Entry?
    @State private var showSettings = false
    @FocusState private var inputFocused: Bool

    private var key: DayKey { day ?? store.today }
    private var isToday: Bool { key == store.today }

    var body: some View {
        let entries = store.entries(on: key)
        List {
            if let household = store.household, let clock = store.clock {
                DayHeader(
                    totals: DayTotals(entries),
                    household: household,
                    paceFraction: isToday ? clock.paceFraction(at: store.now) : nil
                )
                .listRowSeparator(.hidden)
            }

            if entries.isEmpty, store.loadedDays.contains(key) {
                Text("Nothing logged yet.")
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            }

            ForEach(entries) { entry in
                EntryRow(entry: entry) { editing = entry }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", role: .destructive) {
                            Task { await store.delete(entry) }
                        }
                    }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .animation(.default, value: entries.map(\.id))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            InputBar(day: key, focused: $inputFocused)
        }
        .navigationTitle(store.clock?.dayTitle(key, today: store.today) ?? "")
        .navigationBarTitleDisplayMode(day == nil ? .large : .inline)
        .toolbar {
            if day == nil {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        HistoryView()
                    } label: {
                        Label("History", systemImage: "calendar")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
        }
        .sheet(item: $editing) { entry in
            EntryEditView(entry: entry)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .task(id: key) {
            await store.loadDay(key)
        }
    }
}

/// Calories so far against the target, a progress bar with a marker for
/// where pace says the day should be, and the macro totals.
struct DayHeader: View {
    let totals: DayTotals
    let household: Household
    /// Share of the day window that has passed; nil on past days.
    let paceFraction: Double?

    private var progress: Double {
        guard household.calorieTarget > 0 else { return 0 }
        return min(1, Double(totals.calories) / Double(household.calorieTarget))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(totals.calories.groupedText)
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .contentTransition(.numericText())
                Text("of \(household.calorieTarget.groupedText) kcal")
                    .foregroundStyle(.secondary)
            }

            PaceBar(progress: progress, pace: paceFraction)
                .frame(height: 10)

            HStack(spacing: 16) {
                if let target = household.proteinTargetG {
                    macro("Protein", "\(Int(totals.proteinG.rounded())) of \(target) g")
                } else {
                    macro("Protein", totals.proteinG.gramsText)
                }
                macro("Carbs", totals.carbsG.gramsText)
                macro("Fat", totals.fatG.gramsText)
            }
            .font(.subheadline)

            if let paceFraction, paceFraction > 0, paceFraction < 1 {
                let expected = Int((Double(household.calorieTarget) * paceFraction / 10).rounded()) * 10
                Text("On pace would be about \(expected.groupedText) kcal by now.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func macro(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value)
        }
    }
}

struct PaceBar: View {
    let progress: Double
    let pace: Double?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(.systemGray5))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(0, proxy.size.width * progress))
                if let pace {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary)
                        .frame(width: 2, height: proxy.size.height + 8)
                        .offset(x: min(proxy.size.width - 2, max(0, proxy.size.width * pace - 1)))
                }
            }
            .animation(.default, value: progress)
        }
    }
}

/// Time, description, calories and protein. Tap to edit.
struct EntryRow: View {
    let entry: Entry
    let onEdit: () -> Void

    @Environment(AppStore.self) private var store

    var body: some View {
        let status = entry.displayStatus(now: store.now)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(store.clock?.timeText(entry.eatenAt) ?? "")
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.description)
                switch status {
                case .estimating:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Estimating…")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                case .failed:
                    Text("Couldn't estimate this.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        if store.canRetry(entry) {
                            Button("Retry") { Task { await store.retry(entry) } }
                        }
                        Button("Enter numbers by hand", action: onEdit)
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                case .ready:
                    EmptyView()
                }
            }

            Spacer(minLength: 8)

            if status == .ready {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\((entry.calories ?? 0).groupedText)")
                        .monospacedDigit()
                    Text("\((entry.proteinG ?? 0).gramsText) protein")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
        .accessibilityAddTraits(.isButton)
    }
}
