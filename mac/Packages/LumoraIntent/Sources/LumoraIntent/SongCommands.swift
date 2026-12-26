// Saving, opening and starting songs (saveSong, openSong and startNewSong in src/main.ts), for what's said and
// what's clicked alike: what happened, and what to say about it.
import LumoraCore

/// A song command that went through, with the name of the song that's now open.
public enum SongEvent: Equatable, Sendable {
    case saved(name: String)
    case opened(name: String)
    case started(name: String)
}

public enum SongOutcome: Equatable, Sendable {
    case done(SongEvent)
    case failed(String)

    public var event: SongEvent? { if case .done(let event) = self { event } else { nil } }

    /// What to show. Nil after a save: Claude's own reply, or the Songs panel, says that.
    public var answer: String? {
        switch self {
        case .done(.saved): nil
        case .done(.opened(let name)): "“\(name)”"
        case .done(.started): "New song"
        case .failed(let error): error
        }
    }
}

@MainActor
public struct SongCommands {
    private let document: SongDocument
    private let library: SongLibrary

    public init(document: SongDocument, library: SongLibrary) {
        self.document = document
        self.library = library
    }

    /// Saves the open song, under a new name if one is given.
    public func save(as name: String?) -> SongOutcome {
        switch document.save(name) {
        case .ok(let name): .done(.saved(name: name))
        case .failed(let error): .failed(error)
        }
    }

    public func open(id: String) -> SongOutcome {
        switch document.open(id) {
        case .ok(let name): .done(.opened(name: name))
        case .failed(let error): .failed(error)
        }
    }

    public func open(named name: String?) -> SongOutcome {
        guard let name else { return .failed("Which song?") }
        guard let stored = library.find(named: name) else { return .failed("No song called “\(name)”") }
        return open(id: stored.id)
    }

    public func startNew() -> SongOutcome {
        switch document.startNew() {
        case .ok(let name): .done(.started(name: name))
        case .failed(let error): .failed(error)
        }
    }

    /// Carries out "save this as …", "load …", "new song".
    func run(_ command: SongCommand) -> SongOutcome {
        switch command.action {
        case .save: save(as: command.name)
        case .load: open(named: command.name)
        case .new: startNew()
        case .undo, .redo, .back: .failed("That's about this song, not the kept ones")
        }
    }
}
