// How numbers and saved songs are worded on screen.
import Foundation
import LumoraCore

/// A number as JavaScript prints it: "120", "121.5".
func numberText(_ n: Double) -> String { JSONValue.number(n).text }

/// JavaScript's toFixed.
func fixed(_ n: Double, _ places: Int) -> String { String(format: "%.\(places)f", n) }

/// "D minor · 122 BPM · 5 tracks · saved 3 min ago" (describeSaved in src/ui/songsPanel.ts)
func describeSaved(_ saved: StoredSong, now: Date) -> String {
    let song = saved.song
    let tracks = "\(song.tracks.count) \(song.tracks.count == 1 ? "track" : "tracks")"
    return [song.key, "\(numberText(song.bpm)) BPM", tracks, "saved \(ago(now.timeIntervalSince1970 * 1000 - saved.savedAt))"]
        .joined(separator: " · ")
}

private func ago(_ milliseconds: Double) -> String {
    let minutes = Int((milliseconds / 60_000).rounded())
    if minutes < 1 { return "just now" }
    if minutes < 60 { return "\(minutes) min ago" }
    let hours = Int((Double(minutes) / 60).rounded())
    if hours < 24 { return "\(hours) h ago" }
    let days = Int((Double(hours) / 24).rounded())
    return days == 1 ? "yesterday" : "\(days) days ago"
}
