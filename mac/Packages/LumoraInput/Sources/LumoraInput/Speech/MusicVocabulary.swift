// The words people say to Lumora, for the recognizer to expect, and the few it still mishears.
import Foundation

public enum MusicVocabulary {
    /// Phrases the recognizer is told to expect (its contextual strings): chord names, instruments and effects.
    public static let phrases = [
        "D minor 7", "F major 7", "Dm7", "Fmaj7", "Am9", "C sharp", "B flat", "sus2", "major 7th", "minor 7th",
        "BPM", "bassline", "bass line", "slap bass", "sub bass", "acid bass", "arpeggiator", "arp", "Leslie", "phaser",
        "chorus", "reverb", "delay", "tambourine", "shaker", "cowbell", "conga", "clap", "hi-hat", "four on the floor",
        "house piano", "Wurlitzer", "organ", "strings", "brass", "synth", "lead line", "disco", "lo-fi",
    ]

    /// A command as heard, with the music words the recognizer gets wrong put right. "Bassline" comes back as
    /// "baseline" even with the vocabulary (it did in Kory's voice), or as "vaseline" (in the Mac's own Samantha
    /// voice), and the offline rules only know "bass". Lyrics are left as sung.
    public static func commandText(_ heard: String) -> String {
        var text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        for (pattern, replacement) in fixes {
            text = pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }
        return text
    }

    /// Each pattern and its replacement, matched with case as written (the replacements keep the speaker's capital).
    private static let fixes: [(NSRegularExpression, String)] = [
        // "baseline", "base line", "base-line" -> "bassline", keeping a plural.
        (#"\b([Bb])ase[- ]?(line)(s?)\b"#, "$1ass$2$3"),
        (#"\bVaseline(s?)\b"#, "Bassline$1"),
        (#"\bvaseline(s?)\b"#, "bassline$1"),
        // "base" where it can only be the instrument: "the base", "slap base", "base guitar", "base drum".
        (#"\b([Tt]he|[Aa]|[Ss]lap|[Ss]ub|[Aa]cid|[Ll]ive|[Ss]ynth|[Ww]alking|[Ff]unky|[Ff]at|[Dd]eep) base\b"#, "$1 bass"),
        (#"\b([Bb])ase (guitar|part|track|note|notes|drum|sound|riff|groove)\b"#, "$1ass $2"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
}
