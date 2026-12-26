// The Songs panel (src/ui/songsPanel.ts): name the open song, open or delete a kept one (named songs and
// drafts), or start a new one.
import Foundation
import LumoraCore
import LumoraIntent
import Observation

@MainActor
@Observable
public final class SongsPanel {
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let detail: String
        public let isDraft: Bool
        public let isOpen: Bool
    }

    /// What the panel asks the studio to do; the studio logs it and answers on the status line too.
    struct Actions {
        var save: (String) -> SongOutcome
        var open: (String) -> SongOutcome
        var startNew: () -> SongOutcome
    }

    public private(set) var isOpen = false
    /// The name box.
    public var name = ""
    public private(set) var note = ""
    /// Every kept song, newest first.
    public private(set) var rows: [Row] = []

    @ObservationIgnored private let library: SongLibrary
    @ObservationIgnored private let document: SongDocument
    @ObservationIgnored private let actions: Actions

    init(library: SongLibrary, document: SongDocument, actions: Actions) {
        self.library = library
        self.document = document
        self.actions = actions
    }

    public func open() {
        name = document.draft ? "" : document.name
        note = ""
        refresh()
        isOpen = true
    }

    public func close() { isOpen = false }

    public func save() {
        switch actions.save(name) {
        case .done:
            note = "Saved “\(document.name)”"
            refresh()
        case .failed(let error): note = error
        }
    }

    public func open(_ row: Row) {
        switch actions.open(row.id) {
        case .done: close()
        case .failed(let error):
            note = error
            refresh()
        }
    }

    /// Deletes a song for good. The view asks first.
    public func delete(_ row: Row) {
        switch document.delete(row.id) {
        case .ok: note = "Deleted “\(row.name)”"
        case .failed(let error): note = error
        }
        refresh()
    }

    public func startNew() {
        switch actions.startNew() {
        case .done: close()
        case .failed(let error): note = error
        }
    }

    private func refresh() {
        let now = Date()
        rows = library.list().map { saved in
            Row(id: saved.id, name: saved.name, detail: describeSaved(saved, now: now), isDraft: saved.draft, isOpen: saved.id == document.openId)
        }
    }
}
