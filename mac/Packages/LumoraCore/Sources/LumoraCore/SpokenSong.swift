/// A song made by saying sentences to the offline rules, as someone with no network would: how the tools and
/// tests write a reference song down.
@MainActor
public enum SpokenSong {
    /// Says each sentence in turn to `song`. Returns the song it leaves and what should be known about it:
    /// each warning from an edit, and each sentence the rules found nothing to do for.
    public static func make(from song: Song = .empty(), takes: [MelodyTake] = [], name: String = "", saying sentences: [String]) -> (song: Song, warnings: [String]) {
        let session = Session()
        session.load(song, takes: takes)
        var warnings: [String] = []
        for sentence in sentences {
            let context = LocalContext(takes: session.takes, lastTrackId: session.lastTrackId, library: LibraryView(current: name, saved: []))
            let intent = parseLocally(sentence, song: session.song, context: context)
            if intent.ops.isEmpty { warnings.append("the offline rules found nothing to do for “\(sentence)”") }
            warnings += session.apply(said: sentence, intent: intent).result.warnings
        }
        return (session.song, warnings)
    }
}
