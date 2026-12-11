import SwiftUI

/// Deezer search API: no key, current catalog (iTunes Search missed recent releases).
/// ~50 requests per 5 seconds. IDs are "dz_<id>", the same as the demo data, so adding an
/// album that's already in the demo library is caught as a duplicate.
enum Deezer {
    private struct Response: Decodable { let data: [Result] }
    private struct Result: Decodable {
        struct Artist: Decodable { let name: String }
        let id: Int
        let title: String
        let artist: Artist
        let cover_xl: String?
        let record_type: String?   // "album", "ep", "single", "compile"
    }

    static func searchAlbums(_ term: String) async throws -> [Album] {
        var components = URLComponents(string: "https://api.deezer.com/search/album")!
        components.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "limit", value: "50"),
        ]
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        return try JSONDecoder().decode(Response.self, from: data).data.compactMap { r in
            guard r.record_type != "single" else { return nil }   // albums and EPs only
            return Album(id: "dz_\(r.id)", title: r.title, artist: r.artist.name,
                         coverURL: r.cover_xl.flatMap(URL.init(string:)),
                         listenCount: 0, lastListen: "", deezerID: r.id)
        }
    }
}

/// Search Deezer, tap an album to add it; placement starts right away.
struct SearchView: View {
    let ranker: Ranker
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Album] = []
    @State private var searching = false
    @State private var failed = false
    @State private var searchActive = false

    var body: some View {
        NavigationStack {
            List(results) { album in
                let added = ranker.contains(album.id)
                Button {
                    if ranker.add(album) { dismiss() }
                } label: {
                    HStack(spacing: 12) {
                        Cover(url: album.coverURL).frame(width: 50)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(album.title).lineLimit(2)
                            Text(album.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if added {
                            Text("Added").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(added)
            }
            .overlay {
                if searching && results.isEmpty {
                    ProgressView()
                } else if failed {
                    ContentUnavailableView("Search failed", systemImage: "wifi.exclamationmark",
                                           description: Text("Check your connection and try again."))
                } else if results.isEmpty && !query.isEmpty && !searching {
                    ContentUnavailableView.search(text: query)
                } else if query.isEmpty {
                    ContentUnavailableView("Add an album", systemImage: "magnifyingglass",
                                           description: Text("Search by album or artist."))
                }
            }
            .searchable(text: $query, isPresented: $searchActive, prompt: "Album or artist")
            .task {
                // Activate the search field (raising the keyboard) once the sheet has finished presenting.
                try? await Task.sleep(for: .milliseconds(300))
                searchActive = true
            }
            .task(id: query) { await search() }
            .navigationTitle("Add album")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    /// Debounced: runs 350 ms after typing stops; a new keystroke cancels it.
    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { results = []; failed = false; return }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await Deezer.searchAlbums(term)
            guard !Task.isCancelled else { return }
            results = found
            failed = false
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
