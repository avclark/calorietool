# Shared food log app: build spec

Dec 14, 2026 · @Adam Clark

## Goal

A two-person iPhone app that helps one person eat enough each day. It tracks a daily calorie minimum, not a limit.

- One shared log. Both phones show the same day, live.
- The log records what the tracked person eats. Either person can add, edit or delete entries.
- Logging takes seconds: speak, type or photograph the food. The backend estimates calories, protein, carbs and fat.
- The app nudges when the day falls behind pace, because forgetting to eat also means forgetting to log.
- A home and lock screen widget shows today's list and total without opening the app.

This spec is written to be handed to Claude Code as the build brief.

## Decisions

| Decision | Choice | Reason |
| --- | --- | --- |
| Platform | Native SwiftUI, iPhone only | Widgets and dependable voice input need a native app |
| Distribution | Installed from Xcode onto two registered phones | No App Review and no 90-day TestFlight expiry |
| Backend | Supabase: Postgres, Realtime, Edge Functions, scheduled jobs | One service covers sync, estimates and nudges |
| Estimates | Claude API, called only from an Edge Function | The API key never ships in the app; one call handles text and photos |
| Who is tracked | One person; either person can log for her | Matches how the couple will use it |
| Target | Daily calories set by hand in Settings; protein target optional | No formula or profile needed |
| Sign-in | No login screen; each phone joins with a household code once | Two users do not need accounts |
| Nudges | Tracked person and partner together, at every checkpoint she is behind | The partner can check in personally straight away |
| Day window | 6:00 AM to 9:00 PM, editable | Drives the pace math |
| Repeat meals | Not in v1 | Keeps the first build small; history makes it easy to add |

## Architecture

*Diagram: Both phones sync through Supabase, which also estimates and nudges (architecture · two phones, Supabase, two outside services)*

The phones only ever talk to Supabase. Supabase holds the data, calls Claude for estimates, and sends pushes through Apple.

- **iOS app:** SwiftUI, one Xcode project with an app target and a widget extension that share an App Group. Deployment target is the older of the two phones' iOS versions, no lower than iOS 17.
- **Sync:** the app reads and writes `entries` directly with the Supabase Swift client and subscribes to Realtime changes for the household.
- **Auth:** anonymous Supabase sign-in per phone. A `join` Edge Function checks the household code and creates the `members` row. Row-level security limits every table to the member's household.
- **Edge Functions:** `join`, `estimate`, `nudge-tick` and `entry-changed` (sends the background push that refreshes the other phone's widget).
- **Secrets:** the Anthropic key, APNs key and join code live only in Supabase function secrets.
- **Repository:** `ios/` for the Xcode project and `supabase/` for migrations and functions, with a README that lists the manual setup steps.

## Data model

Five Postgres tables, all scoped to one household by row-level security.

| Table | Key columns | Notes |
| --- | --- | --- |
| `households` | `id`, `join_code_hash`, `timezone`, `day_start`, `day_end`, `calorie_target`, `protein_target_g` | One row. Defaults: America/New\_York, 06:00, 21:00. Protein target is nullable. |
| `members` | `id`, `household_id`, `auth_user_id`, `display_name`, `role` | `role` is `tracked` or `supporter`. Each phone signs in anonymously and maps to one member. |
| `entries` | `id`, `household_id`, `logged_by`, `eaten_at`, `description`, `source`, `calories`, `protein_g`, `carbs_g`, `fat_g`, `items`, `status`, `edited_manually` | `source` is `text`, `voice` or `photo`. `items` is a JSON breakdown per food. `status` is `estimating`, `ready` or `failed`. |
| `device_tokens` | `member_id`, `apns_token`, `environment`, `updated_at` | `environment` is `sandbox` for Xcode installs. |
| `nudges` | `id`, `household_id`, `local_date`, `checkpoint`, `sent_at`, `calories_at_send`, `expected_at_send` | One row per checkpoint sent. Prevents duplicate sends. |

Rules that apply across tables:

- A day is a calendar date in the household time zone. Totals and history group `eaten_at` by that local date.
- Photos are sent for estimation and then discarded. Nothing is kept in storage.
- Deleting an entry is a hard delete.

## Screens

Three screens plus a one-time join step. The look should be as plain as Apple Notes.

### Today

- Header: calories so far against the target, a progress bar with a marker for where pace says the day should be, and protein, carbs and fat totals.
- List: today's entries in time order. Each row shows time, description, calories and protein.
- Input bar pinned to the bottom: a text field, a microphone button and a camera button.
- Tap a row to edit the description, the numbers or the time, or to delete it.
- Changes from the other phone appear live.

### History

- A list of every day since tracking began, newest first, with total calories, protein and whether the target was met.
- Tap a day to open it in the same layout as Today. Past days stay editable.

### Settings

- Your name and role (tracked or supporter).
- Daily calorie target and optional protein target.
- Day start and end times.
- Notifications on or off for this phone.

### First launch

- Enter the household code, your name and your role. After that the app opens straight to Today.

## Logging flow

Every input becomes a text description, a photo or both, and goes through one `estimate` Edge Function.

1. The person types, taps the microphone and speaks, or takes a photo. A photo can carry an optional typed or spoken note.
2. Voice is transcribed on the phone with Apple's Speech framework. The transcript lands in the text field so it can be corrected before sending.
3. The app inserts the entry at once with status `estimating`, so both phones see it immediately.
4. The app calls `estimate`. Photos are downscaled to about 1024 px on the long edge first.
5. The function calls the Claude API and writes the numbers back to the entry, setting status to `ready`.
6. If the call fails, status becomes `failed` and the row offers Retry and Enter numbers by hand.

The function asks Claude for strict JSON in this shape:

```json
{
  "title": "Two eggs and buttered toast",
  "items": [
    {"name": "Scrambled eggs", "quantity": "2 large", "calories": 180, "protein_g": 12, "carbs_g": 2, "fat_g": 14},
    {"name": "Buttered toast", "quantity": "1 slice", "calories": 150, "protein_g": 5, "carbs_g": 26, "fat_g": 3}
  ],
  "totals": {"calories": 330, "protein_g": 17, "carbs_g": 28, "fat_g": 17},
  "eaten_at": null
}
```

Rules for the estimate:

- Assume typical home portions when no amount is given. Never ask a follow-up question.
- If the description states a time ("a sandwich at noon"), return it in `eaten_at`. Otherwise the entry keeps the time it was logged.
- Editing a description re-runs the estimate. Editing numbers by hand sets `edited_manually` and the numbers are never overwritten.
- Use a current Claude model that accepts images (`claude-sonnet-5-5` at the time of writing; confirm the name in the API docs).

## Nudges

A nudge fires only when the day is behind pace, and it goes to both people at the same time.

### Pace

Expected calories rise in a straight line across the day window:

```latex
\text{expected}(t) = \text{target} \times \frac{t - \text{day start}}{\text{day end} - \text{day start}}
```

The day is behind when logged calories are below 85% of expected.

### Checkpoints

Checkpoints run every 3 hours, starting 4 hours after day start and ending 2 hours before day end. With a 6:00 AM to 9:00 PM window and a 2,000 kcal target:

| Checkpoint | Share of target expected | Expected kcal | Nudge if below |
| --- | --- | --- | --- |
| 10:00 AM | 27% | 533 | 453 |
| 1:00 PM | 47% | 933 | 793 |
| 4:00 PM | 67% | 1,333 | 1,133 |
| 7:00 PM | 87% | 1,733 | 1,473 |

### Rules

- At each checkpoint, if the day is behind, send a push to every member, tracked and supporter alike, and record a `nudges` row.
- On pace means silence. No congratulation pushes and no end-of-day summary.
- No pushes outside the day window.
- Wording is neutral and factual, never scolding.

Example copy:

- Tracked person: "It's 1:00 PM. On pace would be about 930 kcal. You're at 400."
- Partner: "It's 1:00 PM. On pace would be about 930 kcal. She's at 400."

### Mechanics

- A scheduled job (`pg_cron`) calls the `nudge-tick` Edge Function every 15 minutes.
- `nudge-tick` works in the household time zone, checks for a due checkpoint, and sends pushes through APNs with token-based auth (a `.p8` key).
- Each phone registers its APNs token in `device_tokens` on launch.
- Xcode installs use the APNs sandbox host. Store the environment with the token so a later production build keeps working.
- Tapping a nudge opens Today with the input bar focused.

## Widget

A WidgetKit extension shows today's log on the home and lock screens, in the spirit of the Notes widget.

| Family | Shows |
| --- | --- |
| Home, small | Calories so far against target, with the pace marker |
| Home, medium and large | Today's entries with time and calories, plus the running total |
| Lock screen, rectangular | Total against target and the most recent entry |
| Lock screen, circular | Progress ring toward the target |

- The app writes a snapshot of today to an App Group container on every change and asks WidgetKit to reload.
- The widget's timeline provider also fetches today from Supabase when iOS refreshes it, so it updates without the app being opened.
- When one phone logs an entry, the backend sends a background push to the other phone so its app can refresh the snapshot. iOS throttles these, so the widget can lag by some minutes.
- Tapping the widget opens Today. The medium and large widgets include a Log button that opens the app with the microphone ready.

## Manual setup

Claude Code writes all the code. These steps need a person, and take roughly one to two hours the first time.

- [ ] Create a Supabase project and give Claude Code the project reference so it can apply migrations and deploy functions with the Supabase CLI.
- [ ] Create an Anthropic API key and store it as a Supabase function secret.
- [ ] Choose a household join code and store it as a function secret.
- [ ] In the Apple developer portal, register both iPhones as devices.
- [ ] Create an App ID for the app and one for the widget, with Push Notifications and App Groups enabled, and create the App Group.
- [ ] Create an APNs auth key (`.p8`) and store the key, key ID and team ID as function secrets.
- [ ] In Xcode, select the team, confirm the bundle IDs, and enable Push Notifications, App Groups and Background Modes (remote notifications) on the app target.
- [ ] Turn on Developer Mode on both phones, then build and run to each from Xcode.
- [ ] On each phone, enter the join code and allow notifications, microphone, speech recognition and camera.
- [ ] Add the widgets to each home and lock screen.

Xcode installs stop launching when the provisioning profile expires, typically after about a year. Reinstalling from Xcode renews them, and the data is unaffected because it lives in Supabase.

## Out of scope for v1

- Favorites or one-tap repeat meals
- Barcode scanning and food database lookups
- Apple Health sync
- More than one tracked person
- Charts and weekly trends beyond the day list
- A record of past targets; history compares each day with the current target
- Stored photos
- TestFlight, App Store or web versions

## Acceptance checks

- [ ] An entry typed on one phone appears on the other within a few seconds, without a refresh.
- [ ] Saying "two eggs and a slice of buttered toast" creates an entry with calories, protein, carbs and fat.
- [ ] A photo of a plate creates an entry with a sensible title and numbers.
- [ ] "I had a turkey sandwich at noon", logged at 3:00 PM, is saved with a 12:00 PM time.
- [ ] Editing numbers by hand sticks, and a later description edit does not overwrite them.
- [ ] With nothing logged by 10:00 AM, both phones get a nudge at 10:00 AM.
- [ ] Getting back on pace before 1:00 PM means neither phone gets the 1:00 PM nudge.
- [ ] On-pace days produce no notifications.
- [ ] The home and lock screen widgets show today's entries and total, and update after an entry from the other phone.
- [ ] History lists every past day with its total, and a past day opens and can be edited.
- [ ] The Anthropic API key and APNs key appear nowhere in the app bundle or the repository.

## Project configuration

These values are fixed. Use them exactly.

| Item | Value |
| --- | --- |
| App name | Calorie Tool |
| Supabase project ref | `udhkwgpeqfugjjarhvam` |
| Supabase URL | `https://udhkwgpeqfugjjarhvam.supabase.co` |
| App bundle ID | `com.avclark.calorietool` |
| Widget bundle ID | `com.avclark.calorietool.widget` |
| App Group | `group.com.avclark.calorietool` |
| Apple Team ID | `67DBW6837G` |

These Edge Function secrets are already set in Supabase. Read them by name and never ask for their values:

- `ANTHROPIC_API_KEY`
- `HOUSEHOLD_JOIN_CODE`
- `APNS_KEY_P8` (full contents of the `.p8` file)
- `APNS_KEY_ID`
- `APNS_TEAM_ID`
- `APNS_BUNDLE_ID`

Other setup facts:

- "Enable RLS on new tables automatically" is on for the project. Still enable RLS and add policies explicitly in every migration.
- Supabase is not linked to GitHub. Apply migrations and deploy functions with the Supabase CLI.
- Build in two passes: first logging, estimates and live sync; then push nudges and widgets.
- Write a README that lists every manual Xcode step with the exact names used.
