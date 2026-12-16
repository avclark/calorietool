import Foundation
import Observation
import Supabase

/// The app's single source of truth: who this phone is, the household
/// settings, and the shared log. It reads and writes `entries` directly and
/// applies Realtime changes so both phones show the same day, live.
@MainActor
@Observable
final class AppStore {
    enum Phase: Equatable {
        case loading
        case needsJoin
        case ready
        case offline
    }

    enum JoinError: LocalizedError {
        case wrongCode
        case other(String)

        var errorDescription: String? {
            switch self {
            case .wrongCode: "That code didn't match. Check it and try again."
            case .other(let message): message
            }
        }
    }

    private(set) var phase: Phase = .loading
    private(set) var member: Member?
    private(set) var household: Household? {
        didSet { clock = household.map(HouseholdClock.init) }
    }
    private(set) var clock: HouseholdClock?
    private(set) var entriesByDay: [DayKey: [Entry]] = [:]
    private(set) var loadedDays: Set<DayKey> = []
    private(set) var summaries: [DaySummary] = []

    /// Ticks twice a minute so the pace marker and "today" stay current.
    private(set) var now = Date()

    /// A problem worth telling the person about, shown as an alert.
    var errorMessage: String?

    @ObservationIgnored private let client = SupabaseClient(
        supabaseURL: Config.supabaseURL,
        supabaseKey: Config.supabasePublishableKey
    )
    /// Photos waiting on an estimate, kept in memory only so a failed
    /// estimate can be retried. Nothing is stored on disk or uploaded to storage.
    @ObservationIgnored private var pendingPhotos: [UUID: Data] = [:]
    @ObservationIgnored private var channel: RealtimeChannelV2?
    @ObservationIgnored private var listeners: [Task<Void, Never>] = []
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var wantsSummaries = false

    var today: DayKey { clock?.dayKey(for: now) ?? "" }

    // MARK: Launch and joining

    func start() async {
        startTicker()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-sampleData") {
            loadSampleData()
            return
        }
        #endif
        guard let session = client.auth.currentSession else {
            phase = .needsJoin
            return
        }
        phase = .loading
        do {
            let members: [Member] = try await client.from("members")
                .select()
                .eq("auth_user_id", value: session.user.id.uuidString)
                .execute()
                .value
            guard let member = members.first else {
                phase = .needsJoin
                return
            }
            let household: Household = try await client.from("households")
                .select(Household.columns)
                .eq("id", value: member.householdId.uuidString)
                .single()
                .execute()
                .value
            self.member = member
            self.household = household
            phase = .ready
            await subscribe()
        } catch {
            phase = .offline
        }
    }

    func join(code: String, name: String, role: Role) async throws {
        struct Request: Encodable {
            let code: String
            let display_name: String
            let role: Role
        }
        struct Response: Decodable {
            let member: Member
            let household: Household
        }
        do {
            if client.auth.currentSession == nil {
                try await client.auth.signInAnonymously()
            }
            let response: Response = try await client.functions.invoke(
                "join",
                options: try await functionOptions(body: Request(code: code, display_name: name, role: role))
            )
            member = response.member
            household = response.household
            phase = .ready
            await subscribe()
        } catch FunctionsError.httpError(let status, _) where status == 403 {
            throw JoinError.wrongCode
        } catch {
            throw JoinError.other("Couldn't join. Check the connection and try again.")
        }
    }

    /// Edge Functions identify the phone from its session token.
    private func functionOptions(body: some Encodable) async throws -> FunctionInvokeOptions {
        let session = try await client.auth.session
        return FunctionInvokeOptions(
            headers: ["Authorization": "Bearer \(session.accessToken)"],
            body: body,
            timeoutInterval: 90
        )
    }

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.now = Date()
            }
        }
    }

    /// Catches up after the app was in the background, where Realtime is paused.
    func appBecameActive() async {
        now = Date()
        guard phase == .ready else {
            if phase == .offline { await start() }
            return
        }
        await reloadHousehold()
        for key in loadedDays { await loadDay(key) }
        if wantsSummaries { await loadSummaries() }
    }

    // MARK: Reading

    func entries(on key: DayKey) -> [Entry] {
        entriesByDay[key] ?? []
    }

    func loadDay(_ key: DayKey) async {
        guard let range = clock?.interval(of: key) else { return }
        do {
            let rows: [Entry] = try await client.from("entries")
                .select()
                .gte("eaten_at", value: Self.iso(range.start))
                .lt("eaten_at", value: Self.iso(range.end))
                .order("eaten_at")
                .execute()
                .value
            entriesByDay[key] = rows
            loadedDays.insert(key)
        } catch {
            if !loadedDays.contains(key) { errorMessage = "Couldn't load the log. Check the connection." }
        }
    }

    func loadSummaries() async {
        wantsSummaries = true
        do {
            summaries = try await client.rpc("day_summaries").execute().value
        } catch {
            // History keeps showing what it had.
        }
    }

    private func reloadHousehold() async {
        guard let id = household?.id else { return }
        let fresh: Household? = try? await client.from("households")
            .select(Household.columns)
            .eq("id", value: id.uuidString)
            .single()
            .execute()
            .value
        if let fresh, fresh != household { household = fresh }
    }

    private static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    // MARK: Realtime

    private func subscribe() async {
        guard channel == nil, let household else { return }
        let channel = client.channel("household-\(household.id.uuidString.lowercased())")
        let entryChanges = channel.postgresChange(AnyAction.self, schema: "public", table: "entries")
        let householdChanges = channel.postgresChange(UpdateAction.self, schema: "public", table: "households")
        self.channel = channel

        listeners.append(Task { [weak self] in
            for await change in entryChanges {
                await self?.apply(change)
            }
        })
        listeners.append(Task { [weak self] in
            for await _ in householdChanges {
                await self?.reloadHousehold()
            }
        })
        // If this fails (no connection), the client keeps retrying, and the app
        // reloads whenever it returns to the foreground.
        try? await channel.subscribeWithError()
    }

    private func apply(_ change: AnyAction) async {
        switch change {
        case .insert(let action):
            await refreshEntry(idText: action.record["id"]?.stringValue)
        case .update(let action):
            await refreshEntry(idText: action.record["id"]?.stringValue)
        case .delete(let action):
            if let id = action.oldRecord["id"]?.stringValue.flatMap(UUID.init(uuidString:)) {
                removeLocal(id)
            }
        }
        if wantsSummaries { await loadSummaries() }
    }

    private func refreshEntry(idText: String?) async {
        guard let id = idText.flatMap(UUID.init(uuidString:)) else { return }
        await refreshEntry(id)
    }

    /// Re-reads one entry so every change arrives through the same decoding path.
    private func refreshEntry(_ id: UUID) async {
        do {
            let rows: [Entry] = try await client.from("entries")
                .select()
                .eq("id", value: id.uuidString)
                .execute()
                .value
            if let entry = rows.first {
                placeLocal(entry)
            } else {
                removeLocal(id)
            }
        } catch {
            // The next foreground refresh will pick it up.
        }
    }

    private func placeLocal(_ entry: Entry) {
        guard let clock else { return }
        removeLocal(entry.id)
        let key = clock.dayKey(for: entry.eatenAt)
        var day = entriesByDay[key] ?? []
        day.append(entry)
        day.sort { ($0.eatenAt, $0.id.uuidString) < ($1.eatenAt, $1.id.uuidString) }
        entriesByDay[key] = day
    }

    private func removeLocal(_ id: UUID) {
        for (key, day) in entriesByDay where day.contains(where: { $0.id == id }) {
            entriesByDay[key] = day.filter { $0.id != id }
        }
    }

    // MARK: Logging

    /// Adds an entry from a description, a photo or both. The entry appears
    /// on both phones at once with status `estimating`; the numbers follow.
    /// Returns false if the entry could not be saved, so the input is kept.
    @discardableResult
    func addEntry(text: String, photo: Data?, spoken: Bool, on key: DayKey) async -> Bool {
        guard let member, let clock else { return false }
        struct NewEntry: Encodable {
            let id: UUID
            let household_id: UUID
            let logged_by: UUID
            let eaten_at: Date
            let description: String
            let source: Entry.Source
            let status: Entry.Status
        }

        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let source: Entry.Source = photo != nil ? .photo : (spoken ? .voice : .text)
        let entry = Entry(
            id: UUID(),
            householdId: member.householdId,
            loggedBy: member.id,
            eatenAt: clock.newEntryTime(on: key, now: Date()),
            description: text.isEmpty ? photoPlaceholder : text,
            source: source,
            items: [],
            status: .estimating,
            editedManually: false,
            updatedAt: Date()
        )
        placeLocal(entry)

        do {
            try await client.from("entries")
                .insert(NewEntry(
                    id: entry.id,
                    household_id: entry.householdId,
                    logged_by: member.id,
                    eaten_at: entry.eatenAt,
                    description: entry.description,
                    source: entry.source,
                    status: .estimating
                ))
                .execute()
        } catch {
            removeLocal(entry.id)
            errorMessage = "Couldn't save that. Check the connection and try again."
            return false
        }

        if let photo { pendingPhotos[entry.id] = photo }
        Task { await estimate(entry.id, text: text, mode: "new") }
        return true
    }

    /// Whether Retry can do anything: it needs the photo (still in memory on
    /// the phone that took it) or a description to work from.
    func canRetry(_ entry: Entry) -> Bool {
        pendingPhotos[entry.id] != nil || entry.description != photoPlaceholder
    }

    func retry(_ entry: Entry) async {
        var retried = entry
        retried.status = .estimating
        retried.updatedAt = Date()
        placeLocal(retried)
        do {
            try await client.from("entries")
                .update(["status": Entry.Status.estimating.rawValue])
                .eq("id", value: entry.id.uuidString)
                .execute()
        } catch {
            placeLocal(entry)
            errorMessage = "Couldn't retry. Check the connection."
            return
        }
        let text = entry.description == photoPlaceholder ? "" : entry.description
        await estimate(entry.id, text: text, mode: "new")
    }

    private func estimate(_ id: UUID, text: String, mode: String) async {
        struct Request: Encodable {
            let entry_id: String
            let text: String?
            let image_base64: String?
            let image_media_type: String?
            let mode: String
        }
        let photo = pendingPhotos[id]
        do {
            try await client.functions.invoke(
                "estimate",
                options: try await functionOptions(body: Request(
                    entry_id: id.uuidString,
                    text: text.isEmpty ? nil : text,
                    image_base64: photo?.base64EncodedString(),
                    image_media_type: photo == nil ? nil : "image/jpeg",
                    mode: mode
                ))
            )
            pendingPhotos[id] = nil
        } catch FunctionsError.httpError {
            // The function answered and has already marked the entry failed.
        } catch {
            // The function was never reached. Mark the entry failed ourselves
            // so the row offers Retry instead of spinning.
            _ = try? await client.from("entries")
                .update(["status": Entry.Status.failed.rawValue])
                .eq("id", value: id.uuidString)
                .eq("status", value: Entry.Status.estimating.rawValue)
                .execute()
        }
        await refreshEntry(id)
    }

    // MARK: Editing

    struct EntryEdit: Equatable {
        var description: String
        var eatenAt: Date
        var calories: Int
        var proteinG: Double
        var carbsG: Double
        var fatG: Double
    }

    /// Saves an edit.
    /// - Changing a number by hand marks the entry `edited_manually`; from
    ///   then on its numbers are never overwritten by an estimate.
    /// - Changing only the description re-runs the estimate.
    func save(_ edit: EntryEdit, for entry: Entry) async {
        struct Patch: Encodable {
            var description: String?
            var eaten_at: Date?
            var calories: Int?
            var protein_g: Double?
            var carbs_g: Double?
            var fat_g: Double?
            var edited_manually: Bool?
            var status: Entry.Status?
        }
        func differs(_ a: Double, _ b: Double?) -> Bool { abs(a - (b ?? 0)) > 0.05 }

        let description = edit.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let descriptionChanged = description != entry.description && !description.isEmpty
        let timeChanged = abs(edit.eatenAt.timeIntervalSince(entry.eatenAt)) >= 1
        let numbersChanged = edit.calories != (entry.calories ?? 0)
            || differs(edit.proteinG, entry.proteinG)
            || differs(edit.carbsG, entry.carbsG)
            || differs(edit.fatG, entry.fatG)
        let wasFailed = entry.displayStatus(now: Date()) == .failed
        // "Enter numbers by hand" on a failed entry counts even if they are all zero.
        let enteringByHand = numbersChanged || (wasFailed && !descriptionChanged)
        let reestimate = descriptionChanged && !numbersChanged && !entry.editedManually

        var patch = Patch()
        var updated = entry
        if descriptionChanged {
            patch.description = description
            updated.description = description
        }
        if timeChanged {
            patch.eaten_at = edit.eatenAt
            updated.eatenAt = edit.eatenAt
        }
        if enteringByHand {
            patch.calories = edit.calories
            patch.protein_g = edit.proteinG
            patch.carbs_g = edit.carbsG
            patch.fat_g = edit.fatG
            patch.edited_manually = true
            patch.status = .ready
            updated.calories = edit.calories
            updated.proteinG = edit.proteinG
            updated.carbsG = edit.carbsG
            updated.fatG = edit.fatG
            updated.editedManually = true
            updated.status = .ready
        } else if reestimate {
            patch.status = .estimating
            updated.status = .estimating
        }
        guard updated != entry else { return }
        updated.updatedAt = Date()
        placeLocal(updated)

        do {
            try await client.from("entries")
                .update(patch)
                .eq("id", value: entry.id.uuidString)
                .execute()
        } catch {
            placeLocal(entry)
            errorMessage = "Couldn't save the change. Check the connection."
            return
        }
        if reestimate {
            await estimate(entry.id, text: description, mode: "edit")
        }
        if wantsSummaries { await loadSummaries() }
    }

    func delete(_ entry: Entry) async {
        removeLocal(entry.id)
        pendingPhotos[entry.id] = nil
        do {
            try await client.from("entries")
                .delete()
                .eq("id", value: entry.id.uuidString)
                .execute()
        } catch {
            placeLocal(entry)
            errorMessage = "Couldn't delete that. Check the connection."
        }
        if wantsSummaries { await loadSummaries() }
    }

    // MARK: Settings

    struct SettingsEdit: Equatable {
        var displayName: String
        var role: Role
        var calorieTarget: Int
        var proteinTargetG: Int?
        var dayStartMinutes: Int
        var dayEndMinutes: Int
    }

    func save(_ edit: SettingsEdit) async -> Bool {
        struct MemberPatch: Encodable {
            let display_name: String
            let role: Role
        }
        struct HouseholdPatch: Encodable {
            let calorie_target: Int
            let protein_target_g: Int?
            let day_start: String
            let day_end: String

            enum CodingKeys: String, CodingKey {
                case calorie_target, protein_target_g, day_start, day_end
            }

            // Written out so a cleared protein target is sent as null.
            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(calorie_target, forKey: .calorie_target)
                try container.encode(protein_target_g, forKey: .protein_target_g)
                try container.encode(day_start, forKey: .day_start)
                try container.encode(day_end, forKey: .day_end)
            }
        }
        guard var member, let household else { return false }
        do {
            let name = edit.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if name != member.displayName || edit.role != member.role {
                try await client.from("members")
                    .update(MemberPatch(display_name: name, role: edit.role))
                    .eq("id", value: member.id.uuidString)
                    .execute()
                member.displayName = name
                member.role = edit.role
                self.member = member
            }
            let start = HouseholdClock.postgresTime(fromMinutes: edit.dayStartMinutes)
            let end = HouseholdClock.postgresTime(fromMinutes: edit.dayEndMinutes)
            // Ask for the readable columns by name. By default an update returns
            // every column, and Postgres refuses the whole update because
            // members may not read `join_code_hash`.
            let saved: Household = try await client.from("households")
                .update(HouseholdPatch(
                    calorie_target: edit.calorieTarget,
                    protein_target_g: edit.proteinTargetG,
                    day_start: start,
                    day_end: end
                ))
                .eq("id", value: household.id.uuidString)
                .select(Household.columns)
                .single()
                .execute()
                .value
            self.household = saved
            return true
        } catch {
            errorMessage = "Couldn't save settings. \(Self.reason(for: error))"
            return false
        }
    }

    /// What actually went wrong, in words for an alert.
    private static func reason(for error: any Error) -> String {
        if let error = error as? PostgrestError {
            return error.code.map { "\(error.message) (\($0))" } ?? error.message
        }
        return error.localizedDescription
    }

    // MARK: Sample data

    #if DEBUG
    /// Fills the app with a sample day for checking layout: launch with the
    /// `-sampleData` argument. Nothing is read from or written to the server.
    private func loadSampleData() {
        let householdId = UUID()
        let member = Member(id: UUID(), householdId: householdId, authUserId: UUID(), displayName: "Sample", role: .supporter)
        let household = Household(
            id: householdId, timezone: "America/New_York", dayStart: "06:00:00", dayEnd: "21:00:00",
            calorieTarget: 2000, proteinTargetG: 90
        )
        self.member = member
        self.household = household
        guard let clock, let midnight = clock.startOfDay(today) else { return }
        func entry(_ hour: Int, _ minute: Int, _ text: String, _ kcal: Int?, _ protein: Double?, _ status: Entry.Status) -> Entry {
            Entry(
                id: UUID(), householdId: householdId, loggedBy: member.id,
                eatenAt: midnight.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60)),
                description: text, source: .text, calories: kcal, proteinG: protein,
                carbsG: kcal.map { Double($0) / 10 }, fatG: kcal.map { Double($0) / 25 },
                items: [], status: status, editedManually: false, updatedAt: Date()
            )
        }
        entriesByDay[today] = [
            entry(8, 10, "Two eggs and buttered toast", 330, 17, .ready),
            entry(12, 0, "Turkey sandwich", 420, 28.6, .ready),
            entry(15, 5, "Greek yogurt with honey and a handful of walnuts", 310, 19, .ready),
            entry(16, 30, "Something unclear", nil, nil, .failed),
            entry(17, 45, "Bowl of oatmeal with banana", nil, nil, .estimating),
        ]
        loadedDays.insert(today)
        phase = .ready
    }
    #endif
}
