import SwiftUI

struct RecordingGroup: Decodable, Identifiable {
    struct Artwork: Decodable { let imageId: Int? }
    struct Metadata: Decodable {
        let title: String?
        let coverImage: Artwork?
        let thumbnailImage: Artwork?
    }
    struct Counts: Decodable { let airingCount: Int? }

    let path: String
    let series: Metadata?
    let movie: Metadata?
    let sport: Metadata?
    let showCounts: Counts?

    var id: String { path }
    var title: String { metadata?.title ?? "Recording" }
    var poster: Int? { metadata?.thumbnailImage?.imageId }
    var cover: Int? { metadata?.coverImage?.imageId }
    var count: Int? { showCounts?.airingCount }

    private var metadata: Metadata? { series ?? movie ?? sport }

    var airingsPath: String? {
        if series != nil { return path + "/episodes" }
        if movie != nil { return path + "/airings" }
        if sport != nil { return path + "/events" }
        return nil
    }
}

#if os(iOS)
struct RecordingsView: View {
    @State private var groups: [RecordingGroup] = []
    @State private var loading = false
    @State private var failed = false
    @State private var loaded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private let client = TabloClient()

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 270 : 105), spacing: 10)], spacing: 14) {
                    ForEach(groups) { group in
                        if let airingsPath = group.airingsPath {
                            NavigationLink {
                                LibraryView(
                                    recordingPaths: airingsPath,
                                    title: group.title,
                                    artwork: ShowArtwork(poster: group.poster, cover: group.cover)
                                )
                            } label: {
                                card(group)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)

                if loading {
                    ProgressView("Loading recordings…")
                        .padding()
                } else if failed {
                    Text("Couldn’t load the recording library.")
                    Button("Retry") { Task { await reload() } }.padding()
                } else if loaded && groups.isEmpty {
                    Text("No recording groups found.").foregroundStyle(.secondary)
                }
            }
            .background(TabloStyle.background.ignoresSafeArea())
            .tabloBars()
            .navigationTitle("Recordings")
            .toolbar {
                NavigationLink {
                    LibraryView()
                } label: {
                    Label("All Recordings", systemImage: "list.bullet")
                }
            }
            .task { if !loaded { await reload() } }
            .refreshable { await reload() }
        }
    }

    private func card(_ group: RecordingGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ShowArtwork(poster: group.poster, cover: group.cover)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
            VStack(alignment: .leading, spacing: 4) {
                Text(group.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let count = group.count {
                    Text("\(count) recorded")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(TabloStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }

        do {
            groups = try await client.recordingGroups()
            loaded = true
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

#endif

struct ShowArtwork: View {
    let poster: Int?
    let cover: Int?
    private let client = TabloClient()

    var body: some View {
        Color.clear
            .overlay {
                if let poster {
                    image(poster, fallback: cover == poster ? nil : cover)
                } else if let cover {
                    image(cover, fallback: nil)
                } else {
                    placeholder
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private func image(_ id: Int, fallback: Int?) -> some View {
        AsyncImage(url: artworkURL(id)) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            case .failure where fallback != nil:
                AsyncImage(url: fallback.map(artworkURL)) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            default:
                placeholder
            }
        }
    }

    private func artworkURL(_ id: Int) -> URL {
        client.base.appendingPathComponent("images").appendingPathComponent(String(id))
    }

    private var placeholder: some View {
        ZStack {
            TabloStyle.header
            Image(systemName: "film")
                .font(.title2)
                .foregroundStyle(TabloStyle.accent)
        }
    }
}

extension TabloClient {
    func recordingGroups() async throws -> [RecordingGroup] {
        let paths: [String] = try await fetch("/recordings/shows")
        var result: [RecordingGroup] = []
        for start in stride(from: 0, to: paths.count, by: 20) {
            let page = Array(paths[start..<min(start + 20, paths.count)])
            let groups: [String: RecordingGroup?] = try await batch(page)
            result += page.compactMap { groups[$0] ?? nil }.filter { $0.airingsPath != nil }
        }
        try Task.checkCancellation()
        return result.sorted { first, second in
            let order = first.title.localizedStandardCompare(second.title)
            return order == .orderedSame ? first.id < second.id : order == .orderedAscending
        }
    }
}
