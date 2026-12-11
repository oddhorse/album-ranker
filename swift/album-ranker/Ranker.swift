import Foundation
import Observation
import SwiftUI

struct RankedAlbum: Identifiable {
    let rank: Int
    let album: Album
    let strength: Double
    let wins: Int
    let losses: Int
    let tooSimilar: Int
    let tooDifferent: Int
    /// No chain of decisive picks puts the album above this one ahead of it:
    /// their order is the model's guess.
    let closeCallWithAbove: Bool
    var id: String { album.id }
}

struct Checkpoint: Codable, Identifiable {
    var id = UUID()
    let name: String
    let date: Date
    let state: Ranker.State
    /// The albums the checkpoint uses, so it still loads after Start over or on a fresh install.
    /// nil for checkpoints saved before this existed (those used demo albums only).
    var albums: [Album]? = nil
}

/// Every pick goes into a log; the displayed order is a Bradley-Terry fit of that log.
/// Binary search over the current order only decides which album to compare against next.
@Observable
final class Ranker {
    struct State: Codable {
        var pool: [String]               // session's album IDs, in placement order
        var placed: [String] = []
        var log: [Comparison] = []
        // binary search for the album being placed
        var window: [String] = []        // placed albums in ranked order when the search began
        var lo = 0
        var hi = 0
        var skipped: Set<Int> = []       // window indices marked "can't compare"
        var opponentIndex: Int?
        var picksForCurrent = 0
        var windowSizeAtStart = 0
        var skippedAlbums: [String]?     // optional so older saves still load
        var spotChecks: [Int]?           // window indices still to check after "too similar"
    }

    private(set) var state: State
    private var history: [State] = []
    /// The window's undo manager, set by the view.
    @ObservationIgnored var undoManager: UndoManager?
    private var strengths: [String: Double] = [:]
    /// Every album the user has added (searched or demo). Saved to library.json.
    private var albumsByID: [String: Album]
    private let sessionSize: Int

    private(set) var checkpoints: [Checkpoint] = []

    /// Which model turns the pick log into the displayed order. Remembered across launches.
    var model: RankingModel = RankingModel(rawValue: UserDefaults.standard.string(forKey: "rankingModel") ?? "")
        ?? .davidson {
        didSet {
            UserDefaults.standard.set(model.rawValue, forKey: "rankingModel")
            refit()
        }
    }

    private static let saveURL = URL.documentsDirectory.appending(path: "ranking-session.json")
    private static let checkpointsURL = URL.documentsDirectory.appending(path: "checkpoints.json")
    private static let libraryURL = URL.documentsDirectory.appending(path: "library.json")

    /// New installs start with an empty library. Installs from before the library existed
    /// (a saved session but no library.json) get the demo albums so their picks survive.
    init(sessionSize: Int) {
        self.sessionSize = sessionSize
        var byID: [String: Album] = [:]
        var migrated = false
        if let data = try? Data(contentsOf: Self.libraryURL),
           let saved = try? JSONDecoder().decode([Album].self, from: data) {
            byID = Self.index(saved)
        } else if FileManager.default.fileExists(atPath: Self.saveURL.path()) {
            byID = Self.index(Self.demoAlbums)
            migrated = true
        }
        albumsByID = byID
        if let data = try? Data(contentsOf: Self.checkpointsURL),
           let saved = try? JSONDecoder().decode([Checkpoint].self, from: data) {
            checkpoints = saved
        }
        if let data = try? Data(contentsOf: Self.saveURL),
           let saved = try? JSONDecoder().decode(State.self, from: data) {
            let (cleaned, changed) = Self.dropMissingAlbums(saved, albumsByID: byID)
            state = cleaned
            refit()
            if changed {
                startSearch()
                save()
            }
        } else {
            state = State(pool: [])
            startSearch()
            save()
        }
        if migrated { saveLibrary() }
    }

    /// Bundled demo albums, decoded once.
    private static let demoAlbums = Album.loadBundled()

    private static func index(_ albums: [Album]) -> [String: Album] {
        Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Reading

    var total: Int { state.pool.count }
    var isDone: Bool { currentID == nil }
    var placingNumber: Int { state.placed.count + 1 }
    var picksForCurrent: Int { state.picksForCurrent }
    var totalPicks: Int { state.log.count }
    var canUndo: Bool { !history.isEmpty }
    /// Picks plain binary search needs for this album; skips add more.
    var expectedPicks: Int { Int(ceil(log2(Double(state.windowSizeAtStart + 1)))) }

    var current: Album? { currentID.flatMap { albumsByID[$0] } }
    var opponent: Album? {
        guard let i = state.opponentIndex, i < state.window.count else { return nil }
        return albumsByID[state.window[i]]
    }

    /// Placed albums by fitted strength, with per-album pick stats and close-call flags.
    var ranking: [RankedAlbum] {
        Self.ranking(of: state, strengths: strengths, albumsByID: albumsByID)
    }

    private static func ranking(of state: State, strengths: [String: Double],
                                albumsByID: [String: Album]) -> [RankedAlbum] {
        let placed = Set(state.placed)
        var wins: [String: Int] = [:], losses: [String: Int] = [:]
        var similar: [String: Int] = [:], different: [String: Int] = [:]
        var beats: [String: Set<String>] = [:]   // decisive picks: winner -> losers
        for c in state.log where placed.contains(c.placing) && placed.contains(c.opponent) {
            switch c.outcome {
            case .placingWins, .opponentWins:
                let (w, l) = c.outcome == .placingWins ? (c.placing, c.opponent) : (c.opponent, c.placing)
                wins[w, default: 0] += 1
                losses[l, default: 0] += 1
                beats[w, default: []].insert(l)
            case .tie:
                similar[c.placing, default: 0] += 1
                similar[c.opponent, default: 0] += 1
            case .skip:
                different[c.placing, default: 0] += 1
                different[c.opponent, default: 0] += 1
            }
        }
        /// Is there a chain of decisive picks from `a` down to `b`?
        func reaches(_ a: String, _ b: String) -> Bool {
            var seen: Set<String> = [a], queue = [a]
            while let x = queue.popLast() {
                for y in beats[x] ?? [] where !seen.contains(y) {
                    if y == b { return true }
                    seen.insert(y)
                    queue.append(y)
                }
            }
            return false
        }
        let ids = Self.rankedIDs(state.placed, strengths: strengths)
        return ids.enumerated().compactMap { i, id in
            guard let album = albumsByID[id] else { return nil }
            return RankedAlbum(
                rank: i + 1,
                album: album,
                strength: strengths[id] ?? 1,
                wins: wins[id] ?? 0,
                losses: losses[id] ?? 0,
                tooSimilar: similar[id] ?? 0,
                tooDifferent: different[id] ?? 0,
                closeCallWithAbove: i > 0 && !reaches(ids[i - 1], id))
        }
    }

    var isEmpty: Bool { state.pool.isEmpty }
    /// In the ranking or queued to be placed. (The library can hold albums that aren't,
    /// e.g. after undoing an add.)
    func contains(_ id: String) -> Bool { state.pool.contains(id) }

    // MARK: Actions

    /// Adds a searched album and makes it the next one to place (right away if nothing
    /// is mid-placement). Returns false if it's already ranked or queued.
    @discardableResult
    func add(_ album: Album) -> Bool {
        guard !contains(album.id) else { return false }
        recordUndo("Add Album")
        albumsByID[album.id] = album
        saveLibrary()
        if isDone {
            state.pool.append(album.id)
            startSearch()
        } else {
            state.pool.insert(album.id, at: state.placed.count + 1)
        }
        save()
        return true
    }

    /// Demo albums (from the bundled Spotify-history data) not yet in the library.
    var demoAlbumsNotInLibrary: Int {
        Self.demoAlbums.filter { albumsByID[$0.id] == nil }.count
    }

    /// Adds the bundled demo albums to the library and queues a weighted draw of them.
    func loadDemoLibrary() {
        for album in Self.demoAlbums where albumsByID[album.id] == nil {
            albumsByID[album.id] = album
        }
        saveLibrary()
        addAlbums(sessionSize)
    }

    func pick(_ outcome: Outcome) {
        guard let currentID, let i = state.opponentIndex else { return }
        recordUndo("Pick")
        state.log.append(Comparison(placing: currentID, opponent: state.window[i], outcome: outcome, date: .now))
        state.picksForCurrent += 1
        if state.spotChecks != nil {
            // Spot-check phase: every answer is just recorded; the model places the album.
            nextSpotCheck()
        } else {
            switch outcome {
            case .placingWins: state.hi = i; chooseOpponent()
            case .opponentWins: state.lo = i + 1; chooseOpponent()
            case .skip, .tie:
                // Neither narrows the search: set this opponent aside and ask the nearest one
                // instead (the album just above it first). "Too similar" is still logged as a tie,
                // so it shows up in close-call flags and in Davidson.
                state.skipped.insert(i)
                chooseOpponent()
            }
        }
        save()
    }

    private func nextSpotCheck() {
        if var checks = state.spotChecks, !checks.isEmpty {
            state.opponentIndex = checks.removeFirst()
            state.spotChecks = checks
        } else {
            state.spotChecks = nil
            place()
        }
    }

    /// Throws away every pick involving this album and places it again from scratch, next in line.
    func rerank(_ id: String) {
        guard state.placed.contains(id) else { return }
        recordUndo("Re-rank")
        state.placed.removeAll { $0 == id }
        state.pool.removeAll { $0 == id }
        state.pool.insert(id, at: state.placed.count)   // placed stays a prefix of pool
        state.log.removeAll { $0.placing == id || $0.opponent == id }
        refit()
        startSearch()
        save()
    }

    /// Removes the album from the ranking along with every pick involving it, so re-adding it
    /// later starts fresh. Its metadata stays in the library (Undo needs it). Undo reverses this.
    func delete(_ id: String) {
        guard state.placed.contains(id) else { return }
        recordUndo("Delete")
        state.placed.removeAll { $0 == id }
        state.pool.removeAll { $0 == id }
        state.log.removeAll { $0.placing == id || $0.opponent == id }
        refit()
        startSearch()
        save()
    }

    /// Test-data only: drop the album being placed from this session (e.g. you don't remember it).
    /// Its picks so far stay in the log but never count, since it's never placed.
    func skipCurrentAlbum() {
        guard let currentID else { return }
        recordUndo("Skip Album")
        state.skippedAlbums = (state.skippedAlbums ?? []) + [currentID]
        state.pool.remove(at: state.placed.count)
        startSearch()
        save()
    }

    /// Bundled albums not yet in the session (skipped ones excluded).
    var albumsLeft: Int { unusedAlbums.count }

    /// Queue more albums by weighted random draw (listens + recency). Existing picks are kept.
    func addAlbums(_ count: Int) {
        let next = Self.weightedDraw(unusedAlbums, count: count)
        guard !next.isEmpty else { return }
        recordUndo("Add Albums")
        let wasDone = isDone
        state.pool += next
        if wasDone { startSearch() }
        save()
    }

    // MARK: Checkpoints

    func saveCheckpoint(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let label = trimmed.isEmpty ? Date.now.formatted(date: .abbreviated, time: .shortened) : trimmed
        let albums = state.pool.compactMap { albumsByID[$0] }
        checkpoints.insert(Checkpoint(name: label, date: .now, state: state, albums: albums), at: 0)
        saveCheckpoints()
    }

    func deleteCheckpoints(at offsets: IndexSet) {
        checkpoints.remove(atOffsets: offsets)
        saveCheckpoints()
    }

    /// The current session ranked by a model other than the selected one (for comparing models).
    func ranking(using other: RankingModel) -> [RankedAlbum] {
        let fitted = other.strengths(for: state.placed, comparisons: state.log)
        return Self.ranking(of: state, strengths: fitted, albumsByID: albumsByID)
    }

    /// Where a checkpoint's albums come from: its own copies, then the library, then the demo data.
    private func albumLookup(for checkpoint: Checkpoint) -> [String: Album] {
        var lookup = Self.index(Self.demoAlbums)
        lookup.merge(albumsByID) { _, library in library }
        lookup.merge(Self.index(checkpoint.albums ?? [])) { _, saved in saved }
        return lookup
    }

    /// The ranking a checkpoint's picks produce.
    func ranking(of checkpoint: Checkpoint) -> [RankedAlbum] {
        let s = checkpoint.state
        let fitted = model.strengths(for: s.placed, comparisons: s.log)
        return Self.ranking(of: s, strengths: fitted, albumsByID: albumLookup(for: checkpoint))
    }

    /// Albums in the checkpoint that can't be found anywhere (dropped on load).
    func missingAlbums(in checkpoint: Checkpoint) -> Int {
        let lookup = albumLookup(for: checkpoint)
        return checkpoint.state.pool.filter { lookup[$0] == nil }.count
    }

    /// Replaces the current session with the checkpoint's, putting its albums back in the library.
    /// Undo can reverse it.
    func load(_ checkpoint: Checkpoint) {
        recordUndo("Load Checkpoint")
        let lookup = albumLookup(for: checkpoint)
        for id in checkpoint.state.pool {
            if let album = lookup[id] { albumsByID[id] = album }
        }
        saveLibrary()
        let (cleaned, changed) = Self.dropMissingAlbums(checkpoint.state, albumsByID: albumsByID)
        state = cleaned
        refit()
        if changed { startSearch() }
        save()
    }

    /// Removes albums no longer in albums.json (e.g. merged editions) from a saved session.
    /// Their picks stay in the log but stop counting. If anything was removed, the search
    /// for the album being placed has to restart.
    private static func dropMissingAlbums(_ s: State, albumsByID: [String: Album]) -> (State, Bool) {
        let missing = Set(s.pool.filter { albumsByID[$0] == nil })
        guard !missing.isEmpty else { return (s, false) }
        var cleaned = s
        cleaned.pool.removeAll { missing.contains($0) }      // placed albums stay a prefix of pool
        cleaned.placed.removeAll { missing.contains($0) }
        return (cleaned, true)
    }

    private func saveCheckpoints() {
        guard let data = try? JSONEncoder().encode(checkpoints) else { return }
        try? data.write(to: Self.checkpointsURL, options: .atomic)
    }

    /// Goes through the undo manager when there is one, so its stack (and the shake-to-undo
    /// alert's "Undo Pick" title) stays in step with `history`.
    func undo() {
        if let undoManager, undoManager.canUndo {
            undoManager.undo()
        } else {
            revert()
        }
    }

    private func revert() {
        guard let previous = history.popLast() else { return }
        state = previous
        refit()
        save()
    }

    /// Saves the current state for undo, and registers it with the system undo manager
    /// (which is what makes shake-to-undo show "Undo <name>").
    private func recordUndo(_ name: String) {
        history.append(state)
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { $0.revert() }
        undoManager.setActionName(name)
    }

    /// Erases the library and every pick (checkpoints are kept).
    func startOver() {
        history = []
        undoManager?.removeAllActions(withTarget: self)
        albumsByID = [:]
        saveLibrary()
        state = State(pool: [])
        refit()
        startSearch()
        save()
    }

    // MARK: Internals

    private var currentID: String? {
        state.placed.count < state.pool.count ? state.pool[state.placed.count] : nil
    }

    private var unusedAlbums: [Album] {
        let used = Set(state.pool).union(state.skippedAlbums ?? [])
        return albumsByID.values.filter { $0.isDemo && !used.contains($0.id) }
    }

    private var rankedIDs: [String] { Self.rankedIDs(state.placed, strengths: strengths) }

    private static func rankedIDs(_ placed: [String], strengths: [String: Double]) -> [String] {
        placed.sorted { a, b in
            let sa = strengths[a] ?? 1, sb = strengths[b] ?? 1
            return sa != sb ? sa > sb : a < b
        }
    }

    /// Years for an album's recency weight to halve.
    static let recencyHalfLifeYears = 1.0

    /// Weighted random draw without replacement. Weight = completed album listens,
    /// halved for every `recencyHalfLifeYears` since the last listen.
    private static func weightedDraw(_ albums: [Album], count: Int) -> [String] {
        let now = Date.now
        let parser = ISO8601DateFormatter()
        var pool = albums
        var weights = albums.map { album -> Double in
            let last = parser.date(from: album.lastListen) ?? now
            let years = max(0, now.timeIntervalSince(last)) / (365.25 * 86_400)
            return Double(max(album.listenCount, 1)) * pow(0.5, years / recencyHalfLifeYears)
        }
        var drawn: [String] = []
        while drawn.count < count, !pool.isEmpty {
            let total = weights.reduce(0, +)
            var index = pool.count - 1
            if total > 0 {
                var r = Double.random(in: 0..<total)
                for (k, w) in weights.enumerated() {
                    if r < w { index = k; break }
                    r -= w
                }
            }
            drawn.append(pool.remove(at: index).id)
            weights.remove(at: index)
        }
        return drawn
    }

    private func refit() {
        strengths = model.strengths(for: state.placed, comparisons: state.log)
    }

    private func startSearch() {
        state.window = rankedIDs
        state.lo = 0
        state.hi = state.window.count
        state.windowSizeAtStart = state.window.count
        state.skipped = []
        state.spotChecks = nil
        state.picksForCurrent = 0
        state.opponentIndex = nil
        if currentID != nil { chooseOpponent() }
    }

    /// Next opponent: the un-skipped album closest to the middle of the window.
    /// Nothing left to compare against means the search is over.
    private func chooseOpponent() {
        let mid = (state.lo + state.hi) / 2
        let candidates = (state.lo..<state.hi).filter { !state.skipped.contains($0) }
        if let best = candidates.min(by: { abs($0 - mid) < abs($1 - mid) }) {
            state.opponentIndex = best
        } else {
            place()
        }
    }

    private func place() {
        guard let currentID else { return }
        state.placed.append(currentID)
        refit()
        startSearch()
    }

    private func saveLibrary() {
        guard let data = try? JSONEncoder().encode(Array(albumsByID.values)) else { return }
        try? data.write(to: Self.libraryURL, options: .atomic)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: Self.saveURL, options: .atomic)
    }
}
