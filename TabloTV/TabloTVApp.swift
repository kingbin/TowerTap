import SwiftUI
import AVKit
import AVFAudio

@main
struct TabloTVApp: App {
    private enum Page: Hashable {
        case live, recordings, guide, scheduled, settings
    }

    @State private var history = PlaybackHistory()
    @State private var lineup = TVLineup()
    @State private var selectedPage: Page = .live
    @AppStorage(TabloClient.hostKey) private var address = ""

    private var canBrowseDVR: Bool {
        TabloClient.isPrivateIPv4(address) || TabloClient.isConfigured
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedPage) {
                if canBrowseDVR {
                    TVSchedule(title: "Live TV").id(address)
                        .tabItem { Label("Live TV", systemImage: "tv") }
                        .tag(Page.live)
                    TVRecordings().id(address)
                        .tabItem { Label("Recordings", systemImage: "video") }
                        .tag(Page.recordings)
                    TVSchedule(title: "Guide").id(address)
                        .tabItem { Label("Guide", systemImage: "calendar") }
                        .tag(Page.guide)
                    ScheduledView().id(address)
                        .tabItem { Label("Scheduled", systemImage: "clock") }
                        .tag(Page.scheduled)
                }
                DVRSettingsView(address: $address)
                    .tabItem { Label("Settings", systemImage: "gearshape") }
                    .tag(Page.settings)
            }
            .onChange(of: canBrowseDVR, initial: true) { _, connected in
                if !connected { selectedPage = .settings }
            }
            .preferredColorScheme(.dark)
            .environment(history)
            .environment(lineup)
            .onChange(of: address) {
                lineup.cancel()
                lineup = TVLineup()
            }
        }
    }
}

struct TVPage<Content: View>: View {
    let title: String
    var horizontalPadding: CGFloat = 76
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                Text(title).font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(TabloStyle.background.ignoresSafeArea())
    }
}

struct TVLoadStatus: View {
    let loading: Bool
    let error: String?
    let empty: String?
    let retry: () async -> Void

    var body: some View {
        if loading {
            ProgressView()
        } else if let error {
            VStack(alignment: .leading, spacing: 18) {
                Text(error)
                Button("Retry") { Task { await retry() } }
            }
        } else if let empty {
            Text(empty).foregroundStyle(.secondary)
        }
    }
}

private struct TVRecordings: View {
    @State private var groups: [RecordingGroup]?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            TVPage(title: "Recordings") {
                NavigationLink("All Recordings") {
                    TVEpisodes(title: "All Recordings", route: "/recordings/airings")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 28), count: 6), alignment: .leading, spacing: 36) {
                    ForEach(groups ?? []) { group in
                        if let route = group.airingsPath {
                            NavigationLink {
                                TVEpisodes(title: group.title, route: route)
                            } label: {
                                VStack(alignment: .leading, spacing: 10) {
                                    ShowArtwork(poster: group.poster, cover: group.cover)
                                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                    Text(group.title).font(.headline).lineLimit(2)
                                    if let count = group.count {
                                        Text("\(count) recorded").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.card)
                        }
                    }
                }
                TVLoadStatus(loading: loading, error: error, empty: groups?.isEmpty == true ? "No recordings found." : nil, retry: load)
            }
            .task { if groups == nil { await load() } }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            groups = try await TabloClient().recordingGroups()
        } catch {
            if !Task.isCancelled { self.error = "Couldn’t load your recordings." }
        }
    }
}

private struct TVEpisodes: View {
    let title: String
    let route: String

    @Environment(PlaybackHistory.self) private var history
    @State private var paths: [String]?
    @State private var offset = 0
    @State private var entries: [Entry] = []
    @State private var loading = false
    @State private var error: String?
    @State private var playing: Entry?
    @State private var filterSeason: Int?
    @State private var filterYear: Int?
    private let client = TabloClient()

    private var shown: [Entry] {
        entries.filter {
            (filterSeason == nil || $0.recordedSeason == filterSeason)
                && (filterYear == nil || $0.episodeYear == filterYear)
        }
    }

    var body: some View {
        TVPage(title: title) {
            if route != "/recordings/airings", !entries.isEmpty {
                HStack(spacing: 30) {
                    let seasons = Set(entries.compactMap(\.recordedSeason)).sorted()
                    let years = Set(entries.compactMap(\.episodeYear)).sorted(by: >)
                    if !seasons.isEmpty {
                        Picker("Season", selection: $filterSeason) {
                            Text("All Seasons").tag(nil as Int?)
                            ForEach(seasons, id: \.self) { season in Text("Season \(season)").tag(Optional(season)) }
                        }
                    }
                    if !years.isEmpty {
                        Picker("Year", selection: $filterYear) {
                            Text("All Years").tag(nil as Int?)
                            ForEach(years, id: \.self) { year in Text(String(year)).tag(Optional(year)) }
                        }
                    }
                }
                .focusSection()
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 28), GridItem(.flexible())], spacing: 24) {
                ForEach(shown) { entry in
                    Button {
                        playing = entry
                    } label: {
                        EpisodeDetails(entry: entry, progress: history.progress(for: entry), expanded: false)
                            .frame(minHeight: 120)
                            .padding(18)
                    }
                    .buttonStyle(.card)
                }
            }

            if !loading, error == nil, offset < (paths?.count ?? 0) {
                Button("Load More Recordings") { Task { await load() } }
            }
            TVLoadStatus(loading: loading, error: error,
                         empty: paths != nil && shown.isEmpty ? "No recordings match these filters." : nil, retry: load)
        }
        .fullScreenCover(item: $playing) { TVPlayback(entry: $0) }
        .task { if paths == nil || offset == 0 { await load() } }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let all: [String]
            if let paths {
                all = paths
            } else {
                all = try await client.fetch(route)
                try Task.checkCancellation()
                paths = all
            }
            let end = route == "/recordings/airings" ? min(offset + 30, all.count) : all.count
            while offset < end {
                let next = min(offset + 30, end)
                let batchPaths = Array(all[offset..<next])
                let batch: [String: Entry?] = try await client.batch(batchPaths)
                try Task.checkCancellation()
                entries += batchPaths.compactMap { batch[$0] ?? nil }
                offset = next
            }
        } catch {
            if !Task.isCancelled { self.error = "Couldn’t load the episode list." }
        }
    }
}

struct TVPlayback: View {
    let entry: Entry

    @Environment(PlaybackHistory.self) private var history
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var observation: NSKeyValueObservation?
    @State private var start: Double?
    @State private var resume = false
    @State private var completed = false
    @State private var error: String?

    private var recording: Bool { entry.path.hasPrefix("/recordings/") }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player).ignoresSafeArea()
            } else if let error {
                VStack(spacing: 25) {
                    Text(error)
                    if let start, start > 0 {
                        Button("Start from Beginning") { self.start = 0 }
                    }
                    Button("Back") { dismiss() }
                }
            } else if !resume {
                ProgressView("Opening stream…")
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .onExitCommand { dismiss() }
        .alert("Resume Playback?", isPresented: $resume) {
            Button("Continue from \(playbackTimestamp(history.progress(for: entry).position))") {
                start = history.progress(for: entry).position
            }
            Button("Start from Beginning") { start = 0 }
            Button("Cancel", role: .cancel) { dismiss() }
        } message: {
            Text(entry.subtitle ?? entry.title)
        }
        .task {
            guard start == nil, !resume else { return }
            let progress = history.progress(for: entry)
            if recording, !progress.watched, progress.position >= 3 {
                resume = true
            } else {
                start = 0
            }
        }
        .task(id: start) {
            if let start { await play(from: start) }
        }
        .task(id: recording && player != nil) {
            guard recording, player != nil else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
                checkpoint()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { checkpoint() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
            guard recording, let item = event.object as? AVPlayerItem, item === player?.currentItem else { return }
            completed = true
            history.save(.init(position: 0, watched: true), for: entry)
        }
        .onDisappear {
            checkpoint()
            observation = nil
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            if player != nil {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            player = nil
        }
    }

    private func play(from position: Double) async {
        error = nil
        do {
            let url = try await TabloClient().playlist(for: entry.path)
            try Task.checkCancellation()
            let item = AVPlayerItem(url: url)
            let playback = AVPlayer(playerItem: item)
            if position > 0 {
                let time = CMTime(seconds: position, preferredTimescale: 600)
                guard await playback.seek(to: time) else {
                    if !Task.isCancelled { error = "Couldn’t resume this recording." }
                    return
                }
                try Task.checkCancellation()
            }
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setActive(true)
            player = playback
            observation = item.observe(\.status, options: [.new]) { item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor in
                    player = nil
                    error = "The stream stopped. Go back and try again."
                }
            }
            playback.play()
        } catch {
            if !Task.isCancelled { self.error = "Couldn’t open this stream." }
        }
    }

    private func checkpoint() {
        guard recording, !completed, let position = player?.currentTime().seconds,
              position.isFinite, position >= 3 else { return }
        history.save(.init(position: position.rounded(.down), watched: false), for: entry)
    }
}
