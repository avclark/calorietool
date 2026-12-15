# Calorie Tool

A two-person iPhone app that helps one person eat enough each day. Both phones share one food log, live. The full brief is in [SPEC.md](SPEC.md).

**Status: pass one is built** — logging (text, voice, photo), calorie and macro estimates, live sync, History and Settings. Pass two (push nudges and widgets) is not built yet.

```
ios/        Xcode project (SwiftUI app)
supabase/   Database migration, Edge Functions and project config
```

## Run it on a phone

The backend is already deployed, so this is all that is needed for pass one.

1. Open `ios/CalorieTool.xcodeproj` in Xcode. Wait for the Swift package (`supabase-swift`) to finish resolving.
2. In **Xcode ▸ Settings ▸ Accounts**, make sure the Apple ID that belongs to team `67DBW6837G` is signed in.
3. Select the **CalorieTool** project in the navigator, then the **CalorieTool** target, then the **Signing & Capabilities** tab. Check:
   - **Automatically manage signing** is ticked.
   - **Team** is the team with ID `67DBW6837G`.
   - **Bundle Identifier** is `com.avclark.calorietool`.

   Do not add any capabilities yet. Push Notifications, App Groups and Background Modes belong to pass two.
4. On the iPhone: **Settings ▸ Privacy & Security ▸ Developer Mode ▸ On**, then restart when asked.
5. Connect the iPhone by cable, choose it in the run destination menu at the top of the Xcode window (scheme **CalorieTool**), and press **Run** (⌘R). Xcode registers the phone with the team the first time.
6. On the phone, in the app:
   - Enter the household code (the value of the `HOUSEHOLD_JOIN_CODE` secret), your name and your role, then tap **Join**. The code is case-sensitive.
   - The first time you tap the microphone, allow **Microphone** and **Speech Recognition**.
   - The first time you tap the camera, allow **Camera**.
7. Repeat steps 4 to 6 on the second phone, choosing the other role.

Xcode installs stop launching when the provisioning profile expires. Running again from Xcode renews it; the data is unaffected because it lives in Supabase.

### Trying it in the Simulator

Choose any iPhone simulator and Run. Typing and live sync work; the camera falls back to the photo library, and voice input needs a real phone.

To look at the screens without joining, add the launch argument `-sampleData` (**Product ▸ Scheme ▸ Edit Scheme… ▸ Run ▸ Arguments**). This is a debug-only mode that shows a made-up day and never talks to the server.

## What to check for pass one

From the acceptance checks in the spec:

- An entry typed on one phone appears on the other within a few seconds.
- Saying "two eggs and a slice of buttered toast" creates an entry with calories, protein, carbs and fat.
- A photo of a plate creates an entry with a sensible title and numbers.
- "I had a turkey sandwich at noon", logged later, is saved with a 12:00 PM time.
- Editing numbers by hand sticks, and a later description edit does not overwrite them.
- History lists every past day with its total, and a past day opens and can be edited.

## How it works

- **Sign-in:** each phone signs in anonymously with Supabase. The `join` Edge Function checks the household code and creates the phone's `members` row. Row-level security limits every table to the member's household, so a phone that has not joined can read nothing.
- **Logging:** the app inserts the entry with status `estimating`, then calls the `estimate` Edge Function with the description and, for photos, a JPEG downscaled to 1024 px. The function calls the Claude API (`claude-sonnet-5-5`) and writes the numbers back. Photos are never stored.
- **Sync:** the app reads and writes `entries` directly and listens to Supabase Realtime for changes.
- **Days:** a day is a calendar date in the household time zone (`households.timezone`, default `America/New_York`).

### Behaviour worth knowing

- A new entry takes Claude's short title as its description. When you edit a description yourself, your wording is kept and only the numbers are estimated again.
- Once numbers are changed by hand, that entry is never re-estimated.
- An estimate that is still "Estimating…" after two minutes is shown as failed, with **Retry** and **Enter numbers by hand**.
- **Retry** on a photo entry needs the photo, which is only held in memory on the phone that took it. On the other phone, or after the app restarts, a photo entry without a note offers only **Enter numbers by hand**.
- If the Claude API declines a request, the function lets the API retry it once on Anthropic's fallback model (`fallbacks: "default"`).

## Backend

Project ref `udhkwgpeqfugjjarhvam`, URL `https://udhkwgpeqfugjjarhvam.supabase.co`.

Already applied and deployed:

| Piece | Where |
| --- | --- |
| Tables, row-level security, `day_summaries()`, Realtime publication | `supabase/migrations/20261214000000_initial_schema.sql` |
| `join` Edge Function | `supabase/functions/join` |
| `estimate` Edge Function | `supabase/functions/estimate` |
| Anonymous sign-ins enabled | `supabase/config.toml` |

To change the backend later, from the repository root:

```sh
supabase link --project-ref udhkwgpeqfugjjarhvam
supabase db push                          # apply new migrations
supabase functions deploy join estimate   # redeploy functions
supabase config push                      # only if supabase/config.toml changed
```

`supabase config push` shows a diff and asks before applying. In a script or other non-interactive shell it can apply without waiting for an answer, so run it in a terminal and read the diff first.

### Secrets

The functions read these Supabase function secrets by name. None of them is in the app or this repository.

| Secret | Used by |
| --- | --- |
| `ANTHROPIC_API_KEY` | `estimate` |
| `HOUSEHOLD_JOIN_CODE` | `join` |
| `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` | pass two (`nudge-tick`, `entry-changed`) |

The app contains only the project URL and the publishable key, which are safe to ship.

## Changing the Xcode project

`ios/CalorieTool.xcodeproj` is generated from `ios/project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) and committed, so XcodeGen is only needed when targets or build settings change:

```sh
cd ios && xcodegen generate
```

New Swift files under `ios/CalorieTool/` are picked up by regenerating.

## Pass two (not built yet)

Push nudges and widgets. The `device_tokens` and `nudges` tables already exist. Still to come: the `nudge-tick` and `entry-changed` functions, the `pg_cron` schedule, APNs registration, the notifications switch in Settings, and the widget extension (`com.avclark.calorietool.widget`, App Group `group.com.avclark.calorietool`). The Xcode steps for Push Notifications, App Groups and Background Modes will be added here then.
