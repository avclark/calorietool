import Foundation

enum Role: String, Codable, CaseIterable, Identifiable {
    case tracked
    case supporter

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tracked: "I'm the one being tracked"
        case .supporter: "I'm supporting"
        }
    }
}

struct Member: Codable, Equatable, Identifiable {
    var id: UUID
    var householdId: UUID
    var authUserId: UUID
    var displayName: String
    var role: Role

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case authUserId = "auth_user_id"
        case displayName = "display_name"
        case role
    }
}

struct Household: Codable, Equatable, Identifiable {
    var id: UUID
    var timezone: String
    /// Postgres `time`, such as "06:00:00".
    var dayStart: String
    var dayEnd: String
    var calorieTarget: Int
    var proteinTargetG: Int?

    /// The columns a member is allowed to read.
    static let columns = "id,timezone,day_start,day_end,calorie_target,protein_target_g"

    enum CodingKeys: String, CodingKey {
        case id, timezone
        case dayStart = "day_start"
        case dayEnd = "day_end"
        case calorieTarget = "calorie_target"
        case proteinTargetG = "protein_target_g"
    }
}

struct FoodItem: Codable, Hashable {
    var name: String
    var quantity: String?
    var calories: Double?
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?

    enum CodingKeys: String, CodingKey {
        case name, quantity, calories
        case proteinG = "protein_g"
        case carbsG = "carbs_g"
        case fatG = "fat_g"
    }
}

struct Entry: Codable, Equatable, Identifiable {
    enum Source: String, Codable {
        case text, voice, photo
    }

    enum Status: String, Codable {
        case estimating, ready, failed
    }

    var id: UUID
    var householdId: UUID
    var loggedBy: UUID?
    var eatenAt: Date
    var description: String
    var source: Source
    var calories: Int?
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?
    var items: [FoodItem]
    var status: Status
    var editedManually: Bool
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case loggedBy = "logged_by"
        case eatenAt = "eaten_at"
        case description, source, calories
        case proteinG = "protein_g"
        case carbsG = "carbs_g"
        case fatG = "fat_g"
        case items, status
        case editedManually = "edited_manually"
        case updatedAt = "updated_at"
    }

    /// What the row should show. An estimate that has been "in progress" for
    /// minutes was interrupted (the app was closed, the network dropped), so
    /// it is shown as failed and the person can retry.
    func displayStatus(now: Date) -> Status {
        if status == .estimating, now.timeIntervalSince(updatedAt) > 120 { return .failed }
        return status
    }
}

/// Text shown for a photo entry until the estimate names it.
let photoPlaceholder = "Photo"

/// One local day that has entries, from the `day_summaries` database function.
struct DaySummary: Codable, Equatable {
    var localDate: String
    var calories: Int
    var proteinG: Double
    var carbsG: Double
    var fatG: Double
    var entryCount: Int

    enum CodingKeys: String, CodingKey {
        case localDate = "local_date"
        case calories
        case proteinG = "protein_g"
        case carbsG = "carbs_g"
        case fatG = "fat_g"
        case entryCount = "entry_count"
    }
}

struct DayTotals: Equatable {
    var calories = 0
    var proteinG = 0.0
    var carbsG = 0.0
    var fatG = 0.0

    init(_ entries: [Entry] = []) {
        for entry in entries {
            calories += entry.calories ?? 0
            proteinG += entry.proteinG ?? 0
            carbsG += entry.carbsG ?? 0
            fatG += entry.fatG ?? 0
        }
    }
}
