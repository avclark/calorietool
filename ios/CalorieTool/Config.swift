import Foundation

/// Fixed project values. These are safe to ship: the publishable key only
/// identifies the project, and every table is guarded by row-level security.
/// The Anthropic and APNs keys live only in Supabase function secrets.
enum Config {
    static let supabaseURL = URL(string: "https://udhkwgpeqfugjjarhvam.supabase.co")!
    static let supabasePublishableKey = "sb_publishable_15zxu8bdQtI4DmgakqPfzw_inO8ohg6"
    static let appGroup = "group.com.avclark.calorietool"
}
