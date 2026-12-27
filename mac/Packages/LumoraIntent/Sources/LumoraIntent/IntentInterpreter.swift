// What a sentence means: Claude's reading, or the offline rules' (src/intent/client.ts). The app never goes deaf
// because the network did: when Claude can't answer, the rules do, and the reason travels with the result.

import Foundation
import LumoraCore

/// Everything a sentence is read against.
public struct SpeechContext: Sendable {
    public var song: Song
    public var takes: [MelodyTake]
    public var recent: [Exchange]
    /// What "it" means.
    public var lastTrackId: String?
    public var library: LibraryView
    /// What is pointed at: a part is what "it" means, a section is where "drop the bass" and "loop this" mean.
    public var pointed: Pointed?
    /// What "it" means: the part pointed at, else the part changed last.
    public var it: String? { pointed?.part ?? lastTrackId }
    /// A few versions of something are playing in turn, so "the second one" is a choice between them.
    public var isTrying: Bool

    public init(song: Song, takes: [MelodyTake], recent: [Exchange], lastTrackId: String?, library: LibraryView, isTrying: Bool = false, pointed: Pointed? = nil) {
        self.song = song
        self.takes = takes
        self.recent = recent
        self.lastTrackId = lastTrackId
        self.library = library
        self.isTrying = isTrying
        self.pointed = pointed
    }

    /// A new, empty song with nothing said yet.
    public static var empty: SpeechContext {
        SpeechContext(song: .empty(), takes: [], recent: [], lastTrackId: nil, library: LibraryView(current: "Untitled", saved: []))
    }

    /// What Claude is sent for a sentence: the song, the takes, the last few exchanges and the saved songs.
    public func request(for transcript: String) -> IntentRequest {
        IntentRequest(
            // What a click said goes with what the voice said; "save this as…" is about the song, not the part.
            transcript: pointed?.part.flatMap { parseSongCommand(transcript, library: library) == nil ? said(transcript, pointingAt: $0) : nil } ?? transcript,
            song: SongView(song),
            takes: takes.map(TakeSummary.init),
            recent: Array(recent.suffix(IntentInterpreter.recentShown)),
            library: library
        )
    }
}

/// What a sentence asks of the app itself rather than of the song: Claude is never asked.
public enum OwnRequest: Equatable, Sendable {
    /// "Try a few", or a choice between the ones playing.
    case audition(AuditionRequest)
    /// "What can I say?", "what's missing?"
    case question(Question)
    /// "Export it": the song as an audio file.
    case export
}

public struct Interpretation: Equatable, Sendable {
    /// Who answered.
    public enum Source: Equatable, Sendable {
        /// Claude, through the model that answered (a fallback model's, after a refusal).
        case claude(model: String, usage: TokenUsage?)
        /// The offline rules; `problem` says why Claude's answer wasn't used (nil when the rules were asked first
        /// and settled it).
        case rules(problem: String?)
    }

    public var intent: Intent
    /// What in Claude's answer couldn't be used ("no part called strings"); the rest of it is in `intent`.
    public var notes: [String] = []
    /// Something asked of the app itself, which it carries out. The intent is then empty.
    public var own: OwnRequest? = nil
    public var source: Source
    /// From the sentence to the answer, rules included.
    public var duration: Duration

    /// Why Claude's answer wasn't used, when it wasn't.
    public var problem: String? {
        if case .rules(let problem) = source { problem } else { nil }
    }

    /// The label the stream panel shows: "claude-opus-5-5 · 1.2s" or "offline rules".
    public var via: String {
        switch source {
        case .claude(let model, _): "\(model) · \(String(format: "%.1f", duration / .seconds(1)))s"
        case .rules: "offline rules"
        }
    }
}

public struct IntentInterpreter: Sendable {
    /// Who reads a sentence first.
    public enum Order: Sendable {
        /// Claude, with the offline rules when Claude can't answer. What the web app does.
        case claudeFirst
        /// The offline rules, with Claude when they find nothing to do (no edit and no song command). Faster
        /// when the rules know the sentence, but a sentence they half understand ("put my melody on the
        /// piano" reads as "swap the chords to piano") never reaches Claude.
        case rulesFirst
    }

    /// How many earlier exchanges Claude sees, as in the web app.
    public static let recentShown = 6
    /// The web app aborted its request after 20 seconds.
    public static let defaultTimeout: Duration = .seconds(20)

    public let transport: any IntentTransport
    public let order: Order
    public let timeout: Duration

    public init(transport: any IntentTransport, order: Order = .claudeFirst, timeout: Duration = defaultTimeout) {
        self.transport = transport
        self.order = order
        self.timeout = timeout
    }

    public func interpret(_ transcript: String, context: SpeechContext) async -> Interpretation {
        let clock = ContinuousClock()
        let started = clock.now
        let local = LocalContext(takes: context.takes, lastTrackId: context.it, library: context.library)
        func rules(problem: String?) -> Interpretation {
            Interpretation(
                intent: parseLocally(transcript, song: context.song, context: local),
                source: .rules(problem: problem),
                duration: clock.now - started
            )
        }

        // Trying a few, and choosing between them, is the app's own to do: Claude isn't asked, whatever the order.
        let own = parseAudition(transcript, song: context.song, lastTrackId: context.it, isTrying: context.isTrying).map(OwnRequest.audition)
            ?? parseQuestion(transcript).map(OwnRequest.question)
            ?? (asksForExport(transcript) ? .export : nil)
        if let own {
            return Interpretation(intent: Intent(reply: "", ops: []), own: own, source: .rules(problem: nil), duration: clock.now - started)
        }
        // With a section pointed at, what's said of it is the rules' to read: Claude isn't told where the pointing is.
        if let section = context.pointed?.section, let here = parsePointed(transcript, song: context.song, section: section) {
            return Interpretation(intent: here, source: .rules(problem: nil), duration: clock.now - started)
        }
        // A feeling said to an empty song is a whole loop at once, with no wait: the rules have one for it.
        if let start = parseFeeling(transcript, song: context.song) {
            return Interpretation(intent: start, source: .rules(problem: nil), duration: clock.now - started)
        }
        if order == .rulesFirst {
            let first = rules(problem: nil)
            if !first.intent.ops.isEmpty || first.intent.songCommand != nil { return first }
        }

        let request = context.request(for: transcript)
        var outcome = await ask(request, within: timeout)
        // Now and then Claude answers a plain request with nothing at all (2 to 4 of the test set's 83, and right
        // when asked again). Nothing at all is also its answer to "nice", so it is asked once more only when
        // the rules see something to do in the sentence, and inside the same wait. Its second answer stands,
        // nothing included; if there is none, the rules' reading does.
        if case .success(let first) = outcome, first.intent.saysNothing {
            let known = rules(problem: nil).intent
            if !known.ops.isEmpty || known.songCommand != nil {
                switch await ask(request, within: timeout - (clock.now - started)) {
                case .success(var second):
                    if let spent = first.usage, let more = second.usage { second.usage = spent + more }
                    outcome = .success(second)
                case .failure(let failure):
                    return rules(problem: failure.message)
                }
            }
        }
        switch outcome {
        case .success(let answer):
            return Interpretation(
                intent: answer.intent,
                notes: answer.notes,
                source: .claude(model: answer.model, usage: answer.usage),
                duration: clock.now - started
            )
        case .failure(let failure):
            return rules(problem: failure.message)
        }
    }

    /// One real call with a tiny request ("nice", empty song), to tell whether Claude is reachable before a
    /// session starts: the web app's "Check" button.
    public func check() async -> Result<IntentAnswer, IntentFailure> {
        await ask(SpeechContext.empty.request(for: "nice"), within: timeout)
    }

    /// The transport's answer, or a timeout once `timeout` has passed (the request is then cancelled).
    private func ask(_ request: IntentRequest, within timeout: Duration) async -> Result<IntentAnswer, IntentFailure> {
        let transport = transport
        return await withTaskGroup(of: Result<IntentAnswer, IntentFailure>?.self) { group in
            group.addTask {
                do throws(IntentFailure) {
                    return .success(try await transport.interpret(request))
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                // Cancelled when the answer wins; a cancelled sleep must not read as a timeout.
                do { try await Task.sleep(for: timeout) } catch { return nil }
                return .failure(.timedOut)
            }
            var outcome: Result<IntentAnswer, IntentFailure> = .failure(.timedOut)
            for await result in group {
                guard let result else { continue }
                outcome = result
                break
            }
            group.cancelAll()
            return outcome
        }
    }
}
