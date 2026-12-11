import SwiftUI

/// How many demo albums "Load demo library" queues.
let sessionSize = 30
/// How many albums "Add more" queues at a time.
let addBatch = 10

struct ContentView: View {
    @State private var ranker = Ranker(sessionSize: sessionSize)
    @State private var showSearch = false
    @State private var showRanking = false
    @State private var confirmStartOver = false
    @State private var namingCheckpoint = false
    @State private var checkpointName = ""
    @State private var showCheckpoints = false
    @State private var showCompare = false
    @AppStorage("showRankingNumbers") private var showStats = false
    @Environment(\.undoManager) private var undoManager

    private var isComparing: Bool { ranker.current != nil && ranker.opponent != nil }

    var body: some View {
        NavigationStack {
            Group {
                if let current = ranker.current, let opponent = ranker.opponent {
                    comparison(current: current, opponent: opponent)
                } else if ranker.isEmpty {
                    ContentUnavailableView {
                        Label("No albums yet", systemImage: "square.stack")
                    } description: {
                        Text("Add one?")
                    } actions: {
                        Button("Add an album") { showSearch = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    RankingList(albums: ranker.ranking,
                                onRerank: { ranker.rerank($0.id) },
                                onDelete: { ranker.delete($0.id) })
                        .safeAreaInset(edge: .bottom) {
                            Button("Add album", systemImage: "plus") { showSearch = true }
                                .buttonStyle(.borderedProminent)
                                .padding()
                        }
                }
            }
            .onAppear { ranker.undoManager = undoManager }
            .onChange(of: undoManager) { ranker.undoManager = undoManager }
            .navigationTitle(ranker.isEmpty ? "" : ranker.isDone ? "Your ranking" : "Which is better?")
            .toolbar {
                if isComparing {
                    // Bottom bar with a title, so it reads as "undo my last pick" rather than "back".
                    ToolbarItem(placement: .bottomBar) {
                        Button("Undo", systemImage: "arrow.uturn.backward") { ranker.undo() }
                            .labelStyle(.titleAndIcon)
                            .disabled(!ranker.canUndo)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu("More", systemImage: "ellipsis.circle") {
                        Button("Ranking so far", systemImage: "list.number") { showRanking = true }
                            .disabled(ranker.isDone)
                        Divider()
                        Button("Save checkpoint", systemImage: "bookmark") {
                            checkpointName = ""
                            namingCheckpoint = true
                        }
                        Button("Checkpoints", systemImage: "bookmark.circle") { showCheckpoints = true }
                        Divider()
                        Toggle("Show ranking numbers", systemImage: "number", isOn: $showStats)
                        Divider()
                        Menu("Developer", systemImage: "hammer") {
                            Picker("Ranking model", systemImage: "function", selection: $ranker.model) {
                                ForEach(RankingModel.allCases) { Text($0.name).tag($0) }
                            }
                            .pickerStyle(.menu)
                            Button("Compare models", systemImage: "arrow.left.arrow.right") { showCompare = true }
                            Divider()
                            Button("Load demo library (\(ranker.demoAlbumsNotInLibrary) albums)", systemImage: "tray.and.arrow.down") {
                                ranker.loadDemoLibrary()
                            }
                            .disabled(ranker.demoAlbumsNotInLibrary == 0)
                            Button("Add \(addBatch) more demo albums (\(ranker.albumsLeft) left)", systemImage: "plus") {
                                ranker.addAlbums(addBatch)
                            }
                            .disabled(ranker.albumsLeft == 0)
                        }
                        Button("Start over", systemImage: "trash", role: .destructive) { confirmStartOver = true }
                    }
                }
            }
            .confirmationDialog("Start over? This erases your albums and every pick. Checkpoints are kept.", isPresented: $confirmStartOver,
                                titleVisibility: .visible) {
                Button("Start over", role: .destructive) { ranker.startOver() }
            }
            .alert("Save checkpoint", isPresented: $namingCheckpoint) {
                TextField("Name (optional)", text: $checkpointName)
                Button("Save") { ranker.saveCheckpoint(name: checkpointName) }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $showCompare) {
                CompareView(ranker: ranker, right: ranker.model == .davidson ? .bradleyTerry : .davidson,
                            left: ranker.model)
            }
            .sheet(isPresented: $showSearch) {
                SearchView(ranker: ranker)
            }
            .sheet(isPresented: $showCheckpoints) {
                CheckpointsView(ranker: ranker)
            }
            .sheet(isPresented: $showRanking) {
                NavigationStack {
                    RankingList(albums: ranker.ranking)
                        .navigationTitle("So far")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showRanking = false }
                            }
                        }
                }
            }
        }
    }

    private func comparison(current: Album, opponent: Album) -> some View {
        VStack(spacing: 20) {
            HStack(alignment: .top, spacing: 12) {
                AlbumCard(album: current) { ranker.pick(.placingWins) }
                AlbumCard(album: opponent) { ranker.pick(.opponentWins) }
            }
            HStack {
                Button("Too similar") { ranker.pick(.tie) }
                Button("Too different") { ranker.pick(.skip) }
            }
            .buttonStyle(.bordered)
            VStack(spacing: 4) {
                Text("Placing album \(ranker.placingNumber) of \(ranker.total)")
                Text("Pick \(ranker.picksForCurrent + 1)")
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
            .monospacedDigit()
            if current.isDemo {
                Button("Skip this album (don't know it)") { ranker.skipCurrentAlbum() }
                    .font(.footnote)
            }
        }
        .padding()
    }
}

struct AlbumCard: View {
    let album: Album
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Cover(url: album.coverURL)
                Text(album.title).font(.headline).lineLimit(2)
                Text(album.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension Album {
    /// "Album · Artist", so it's clear what kind of thing a row is.
    var subtitle: String { "Album · \(artist)" }
}

struct Cover: View {
    let url: URL?

    var body: some View {
        Color.secondary.opacity(0.15)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    EmptyView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct RankingList: View {
    let albums: [RankedAlbum]
    /// Only the main list offers re-ranking and deleting.
    var onRerank: ((Album) -> Void)? = nil
    var onDelete: ((Album) -> Void)? = nil
    @AppStorage("showRankingNumbers") private var showStats = false

    var body: some View {
        List {
            Section {
                ForEach(albums) { item in
                    row(item)
                        .swipeActions {
                            if let onDelete {
                                Button("Delete", systemImage: "trash", role: .destructive) { onDelete(item.album) }
                            }
                            if let onRerank {
                                Button("Re-rank", systemImage: "arrow.up.arrow.down") { onRerank(item.album) }
                                    .tint(.orange)
                            }
                        }
                        .contextMenu {
                            if let onRerank {
                                Button("Re-rank", systemImage: "arrow.up.arrow.down") { onRerank(item.album) }
                            }
                            if let onDelete {
                                Button("Delete", systemImage: "trash", role: .destructive) { onDelete(item.album) }
                            }
                        }
                }
            }
        }
    }

    private func row(_ item: RankedAlbum) -> some View {
            HStack(spacing: 12) {
                VStack(spacing: 2) {
                    Text("\(item.rank)").monospacedDigit().foregroundStyle(.secondary)
                    if showStats && item.closeCallWithAbove {
                        // order vs the album above is the model's guess, not backed by your picks
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                .frame(width: 28, alignment: .trailing)
                Cover(url: item.album.coverURL).frame(width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.album.title).lineLimit(1)
                    Text(item.album.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if showStats {
                        Text("\(item.wins)W \(item.losses)L · ≈\(item.tooSimilar) · ≠\(item.tooDifferent) · strength \(item.strength, format: .number.precision(.fractionLength(2)))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }
    }
}

struct CheckpointsView: View {
    let ranker: Ranker
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(ranker.checkpoints) { checkpoint in
                    NavigationLink {
                        CheckpointDetail(ranker: ranker, checkpoint: checkpoint) { dismiss() }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(checkpoint.name)
                            Text("\(checkpoint.state.placed.count) albums · \(checkpoint.state.log.count) picks · \(checkpoint.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { ranker.deleteCheckpoints(at: $0) }
            }
            .overlay {
                if ranker.checkpoints.isEmpty {
                    ContentUnavailableView("No checkpoints", systemImage: "bookmark",
                                           description: Text("Save one from the ••• menu."))
                }
            }
            .navigationTitle("Checkpoints")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct CheckpointDetail: View {
    @Bindable var ranker: Ranker
    let checkpoint: Checkpoint
    let onLoad: () -> Void
    @State private var confirmLoad = false

    var body: some View {
        RankingList(albums: ranker.ranking(of: checkpoint))
            .navigationTitle(checkpoint.name)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Load") { confirmLoad = true }
                }
            }
            .confirmationDialog("Load this checkpoint?", isPresented: $confirmLoad, titleVisibility: .visible) {
                Button("Load", role: .destructive) {
                    ranker.load(checkpoint)
                    onLoad()
                }
            } message: {
                let missing = ranker.missingAlbums(in: checkpoint)
                Text("Your current ranking will be replaced. Save a checkpoint first if you want to keep it. Undo can also reverse this."
                     + (missing > 0 ? " \(missing) album(s) no longer in the data will be dropped." : ""))
            }
    }
}

/// Two models ranking the same picks. Rows follow the left model's order;
/// the right column shows where the right model puts each album.
struct CompareView: View {
    let ranker: Ranker
    @State var right: RankingModel
    @State var left: RankingModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let leftOrder = ranker.ranking(using: left)
        let rightOrder = ranker.ranking(using: right)
        let rightPosition = Dictionary(rightOrder.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let n = leftOrder.count
        let pairs = n * (n - 1) / 2
        let disagreements = Self.pairsOrderedDifferently(leftOrder.map(\.id), rightPosition)

        NavigationStack {
            List {
                Section {
                    Picker("Left", selection: $left) {
                        ForEach(RankingModel.allCases) { Text($0.name).tag($0) }
                    }
                    Picker("Right", selection: $right) {
                        ForEach(RankingModel.allCases) { Text($0.name).tag($0) }
                    }
                    LabeledContent("Pairs ordered differently") {
                        Text("\(disagreements) of \(pairs)" + (pairs > 0 ? " (\(Int((Double(disagreements) / Double(pairs) * 100).rounded()))%)" : ""))
                            .monospacedDigit()
                    }
                }
                Section {
                    ForEach(Array(leftOrder.enumerated()), id: \.element.id) { index, item in
                        let other = rightPosition[item.id] ?? index
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 28, alignment: .trailing)
                            Cover(url: item.album.coverURL).frame(width: 36)
                            VStack(alignment: .leading) {
                                Text(item.album.title).lineLimit(1)
                                Text(item.album.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text("\(other + 1)").monospacedDigit()
                                Text(Self.movement(from: index, to: other))
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(other == index ? HierarchicalShapeStyle.tertiary : .secondary)
                            }
                        }
                    }
                } header: {
                    Text("Left order · right rank").textCase(nil)
                }
            }
            .navigationTitle("Compare models")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// "↑3" means the right model puts this album 3 places higher.
    private static func movement(from left: Int, to right: Int) -> String {
        if left == right { return "=" }
        return right < left ? "↑\(left - right)" : "↓\(right - left)"
    }

    /// Number of album pairs the two orders put the other way round (Kendall tau distance).
    private static func pairsOrderedDifferently(_ leftIDs: [String], _ rightPosition: [String: Int]) -> Int {
        let positions = leftIDs.map { rightPosition[$0] ?? 0 }
        var count = 0
        for i in positions.indices {
            for j in positions.indices where j > i && positions[j] < positions[i] {
                count += 1
            }
        }
        return count
    }
}

#Preview {
    ContentView()
}
