import SwiftUI

/// Every day since tracking began, newest first.
struct HistoryView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let byDay = Dictionary(store.summaries.map { ($0.localDate, $0) }, uniquingKeysWith: { first, _ in first })
        let today = store.today
        let first = store.summaries.map(\.localDate).min() ?? today
        let days = store.clock?.days(from: min(first, today), through: today) ?? []
        let target = store.household?.calorieTarget ?? 0

        List(days, id: \.self) { key in
            let summary = byDay[key]
            let calories = summary?.calories ?? 0
            let met = target > 0 && calories >= target
            NavigationLink {
                DayView(day: key)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.clock?.dayTitle(key, today: today) ?? key)
                        Text("\(calories.groupedText) kcal · \((summary?.proteinG ?? 0).gramsText) protein")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if met {
                        Label("Target met", systemImage: "checkmark.circle.fill")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.green)
                    } else if key != today {
                        Text("Under target")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.loadSummaries() }
        .refreshable { await store.loadSummaries() }
    }
}
