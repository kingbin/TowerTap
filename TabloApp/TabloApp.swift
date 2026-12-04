import AVFAudio
import AVKit
import SwiftUI

#if os(iOS)
import MediaPlayer

@main
struct TabloApp: App {
    @State private var history = PlaybackHistory()
    @AppStorage(TabloClient.hostKey) private var address = ""

    private var canBrowseDVR: Bool {
        TabloClient.isPrivateIPv4(address) || TabloClient.buildHost != nil
    }

    var body: some Scene {
        WindowGroup {
            TabView {
                if canBrowseDVR {
                    LiveTVView().id(address)
                        .tabItem { Label("Live TV", systemImage: "tv") }
                    RecordingsView().id(address)
                        .tabItem { Label("Recordings", systemImage: "video") }
                    GuideView().id(address)
                        .tabItem { Label("Guide", systemImage: "calendar") }
                    ScheduledView().id(address)
                        .tabItem { Label("Scheduled", systemImage: "clock") }
                }
                DVRSettingsView(address: $address)
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }
            .id(canBrowseDVR)
            .tint(TabloStyle.accent)
            .preferredColorScheme(.dark)
            .environment(history)
        }
    }
}

#endif

struct TabloClient {
    static let hostKey = "tablo.dvrHost"
    static var buildHost: String? {
        guard let host = Bundle.main.object(forInfoDictionaryKey: "TabloDVRHost") as? String,
              isPrivateIPv4(host) else { return nil }
        return host
    }

    private static var configuredHost: String? {
        if let host = UserDefaults.standard.string(forKey: hostKey), isPrivateIPv4(host) {
            return host
        }
        return buildHost
    }

    private static var simulatorPort: UInt16? {
        #if DEBUG && os(tvOS) && targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["TABLO_SIMULATOR_PROXY_PORT"],
           let port = UInt16(value), port > 0 { return port }
        #endif
        return nil
    }

    static var isConfigured: Bool { configuredHost != nil || simulatorPort != nil }

    static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { part -> UInt8? in
            guard let byte = UInt8(part), String(byte) == part else { return nil }
            return byte
        }
        guard parts.count == 4, bytes.count == 4 else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
    }

    let base: URL

    init(host: String? = nil) {
        if host == nil, let port = Self.simulatorPort {
            base = URL(string: "http://127.0.0.1:\(port)")!
        } else {
            let selected = host.flatMap { Self.isPrivateIPv4($0) ? $0 : nil } ?? Self.configuredHost
            base = URL(string: "http://\(selected ?? "tablo.local"):8885")!
        }
    }

    func fetch<Value: Decodable>(
        _ path: String,
        method: String = "GET",
        body: Data? = nil,
        timeout: TimeInterval = 12
    ) async throws -> Value {
        let data = try await requestData(path, method: method, body: body, timeout: timeout)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Value.self, from: data)
    }

    func requestData(
        _ path: String, method: String, body: Data?, timeout: TimeInterval = 12
    ) async throws -> Data {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              let url = URL(string: path, relativeTo: base)?.absoluteURL,
              url.host == base.host, url.port == base.port
        else { throw URLError(.badURL) }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, [401, 403].contains(status) {
            throw URLError(.userAuthenticationRequired)
        }
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode)
        else { throw URLError(.badServerResponse) }
        return data
    }

    func batch<Value: Decodable>(_ paths: [String]) async throws -> [String: Value?] {
        try await fetch("/batch", method: "POST", body: JSONEncoder().encode(paths))
    }

    func guideAirings(for paths: [String]) async throws -> [GuideAiring] {
        let entries: [String: GuideAiring?] = try await batch(paths)
        return entries.values.compactMap { $0 }
    }

    func playlist(for path: String) async throws -> URL {
        struct Watch: Decodable { let playlistUrl: URL }
        let watch: Watch = try await fetch(path + "/watch", method: "POST")
        guard watch.playlistUrl.host == base.host else { throw URLError(.badURL) }
        return watch.playlistUrl
    }
}

struct Entry: Decodable, Identifiable {
    struct Channel: Decodable {
        let major: Int?
        let minor: Int?
        let name: String?
        let callSign: String?
        let network: String?
        let resolution: String?
        let favourite: Bool?
    }

    struct Airing: Decodable {
        let showTitle: String?
        let datetime: String?
        let duration: Int?
        let channel: EntryChannel?
    }
    struct EntryChannel: Decodable { let channel: Channel? }
    struct Episode: Decodable {
        let title: String?
        let description: String?
        let number: Int?
        let seasonNumber: Int?
        let origAirDate: String?
    }
    struct Video: Decodable { let duration: Double? }
    struct UserInfo: Decodable {
        let position: Double?
        let watched: Bool?
    }

    let path: String
    let channel: Channel?
    let airingDetails: Airing?
    let episode: Episode?
    let videoDetails: Video?
    let userInfo: UserInfo?

    var id: String { path }

    var channelNumber: String? {
        guard let channel, let major = channel.major else { return nil }
        return [major, channel.minor].compactMap { $0 }.map(String.init).joined(separator: ".")
    }

    var channelName: String? { channel.map { $0.name ?? $0.callSign ?? "Channel" } }

    var title: String {
        if let channelName {
            return [channelNumber, channelName].compactMap { $0 }.joined(separator: " ")
        }
        return airingDetails?.showTitle ?? episode?.title ?? "Recording"
    }

    var recordedSeason: Int? {
        guard let season = episode?.seasonNumber, season > 0 else { return nil }
        return season
    }

    var recordedAt: Date? {
        guard let raw = airingDetails?.datetime else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        return ISO8601DateFormatter().date(from: raw) ?? parser.date(from: raw)
    }

    var episodeYear: Int? {
        if let original = episode?.origAirDate, original.count >= 10,
           let year = Int(original.prefix(4)), year > 0 {
            return year
        }
        return recordedAt.map { Calendar.current.component(.year, from: $0) }
    }

    var subtitle: String? {
        guard let episodeTitle = episode?.title, episodeTitle != title else { return nil }
        return episodeTitle
    }
}

#if os(iOS)
struct LibraryView: View {
    @Environment(PlaybackHistory.self) private var history
    var recordingPaths: String? = nil
    var title: String? = nil
    var artwork: ShowArtwork? = nil
    @State private var paths: [String]?
    @State private var entries: [Entry] = []
    @State private var nextIndex = 0
    @State private var loading = false
    @State private var loadID = UUID()
    @State private var message: String?
    @State private var season: Int?
    @State private var year: Int?
    private let client = TabloClient()

    private var seasons: [Int] { Set(entries.compactMap(\.recordedSeason)).sorted() }
    private var years: [Int] { Set(entries.compactMap(\.episodeYear)).sorted(by: >) }
    private var visibleEntries: [Entry] {
        entries.filter { entry in
            (season == nil || entry.recordedSeason == season)
                && (year == nil || entry.episodeYear == year)
        }
    }

    var body: some View {
        List {
            ForEach(visibleEntries) { entry in
                NavigationLink {
                    PlaybackView(entry: entry)
                } label: {
                    EpisodeDetails(entry: entry, progress: history.progress(for: entry), expanded: false)
                        .padding(.vertical, 6)
                }
                .listRowBackground(TabloStyle.surface)
            }

            if loading {
                ProgressView("Loading recordings…")
            } else if let message {
                Text(message).foregroundStyle(.secondary)
                Button("Retry") { Task { await loadPage() } }
            } else if nextIndex < (paths?.count ?? 0) {
                Button("Load more") { Task { await loadPage() } }
            } else if visibleEntries.isEmpty {
                Text(entries.isEmpty ? "No recordings found." : "No recordings match these filters.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(title ?? "All Recordings")
        .tabloList()
        .safeAreaInset(edge: .top, spacing: 0) {
            if recordingPaths != nil {
                filters
            }
        }
        .task {
            if message == nil, paths == nil || nextIndex == 0 ||
                (recordingPaths != nil && nextIndex < (paths?.count ?? 0)) {
                await loadPage()
            }
        }
        .refreshable { await reload() }
    }

    @ViewBuilder
    private var filters: some View {
        if !seasons.isEmpty || !years.isEmpty {
            VStack(alignment: .trailing, spacing: 0) {
                if !seasons.isEmpty {
                    Picker("Season", selection: $season) {
                        Text("All Seasons").tag(nil as Int?)
                        ForEach(seasons, id: \.self) { number in
                            Text("Season \(number)").tag(Optional(number))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                }
                if !seasons.isEmpty, !years.isEmpty {
                    Divider()
                }
                if !years.isEmpty {
                    Picker("Year", selection: $year) {
                        Text("All Years").tag(nil as Int?)
                        ForEach(years, id: \.self) { number in
                            Text(String(number)).tag(Optional(number))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, minHeight: artwork == nil ? nil : 126, alignment: .trailing)
            .padding(.leading, artwork == nil ? 0 : 92)
            .background(alignment: .leading) {
                if let artwork {
                    artwork
                        .frame(width: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(6)
            .background(TabloStyle.surface, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(TabloStyle.background)
        }
    }

    private func reload() async {
        loadID = UUID()
        loading = false
        paths = nil
        entries = []
        nextIndex = 0
        season = nil
        year = nil
        await loadPage()
    }

    private func loadPage() async {
        guard !loading else { return }
        let requestID = loadID
        loading = true
        message = nil
        defer { if loadID == requestID { loading = false } }

        do {
            let allPaths: [String]
            if let paths {
                allPaths = paths
            } else {
                allPaths = try await client.fetch(recordingPaths ?? "/recordings/airings")
                try Task.checkCancellation()
                guard loadID == requestID else { return }
                paths = allPaths
            }
            let end = recordingPaths == nil ? min(nextIndex + 20, allPaths.count) : allPaths.count
            while nextIndex < end {
                let batchEnd = min(nextIndex + 20, end)
                let page = Array(allPaths[nextIndex..<batchEnd])
                let batch: [String: Entry?] = try await client.batch(page)
                try Task.checkCancellation()
                guard loadID == requestID else { return }
                entries += page.compactMap { batch[$0] ?? nil }
                nextIndex = batchEnd
            }
        } catch {
            guard !Task.isCancelled, loadID == requestID else { return }
            message = "Couldn’t load recordings. Check your home network and try again."
        }
    }
}

struct PlaybackView: View {
    let entry: Entry
    var programs: [PlaybackProgram] = []
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(PlaybackHistory.self) private var history
    @State private var player: AVPlayer?
    @State private var status: String?
    @State private var observation: NSKeyValueObservation?
    @State private var playbackStart: Double?
    @State private var resumePrompt = false
    @State private var finished = false
    @State private var showControls = false
    @State private var controlTimeout: UUID?

    private var isRecording: Bool { entry.path.hasPrefix("/recordings/") }

    var body: some View {
        let landscape = verticalSizeClass == .compact
        let showDetails = !landscape
        GeometryReader { viewport in
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let player {
                        PlaybackSurface(player: player)
                        Button {
                            setControlsVisible(!showControls)
                        } label: {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showControls ? "Hide playback controls" : "Show playback controls")
                    }
                    if let status {
                        VStack(spacing: 12) {
                            Text(status)
                            if let playbackStart, playbackStart > 0 {
                                Button("Start from Beginning") { self.playbackStart = 0 }
                            }
                        }
                        .padding()
                    } else if player == nil && !resumePrompt {
                        ProgressView("Opening stream…")
                    }
                }
                .frame(
                    width: viewport.size.width,
                    height: landscape ? viewport.size.height : viewport.size.width * 0.75
                )
                .clipped()
                .overlay {
                    if let player, status == nil {
                        TimelineView(.periodic(from: .now, by: 15)) { context in
                            let onNow = currentProgram(at: context.date)
                            PlaybackTransport(
                                player: player, live: !isRecording, programStarts: programs.map(\.start),
                                title: onNow.map { "\(entry.title) · \($0.title)" } ?? entry.title,
                                landscape: landscape, close: { dismiss() },
                                hide: { setControlsVisible(false) },
                                interaction: { active in
                                    controlTimeout = !active && showControls ? UUID() : nil
                                }
                            )
                        }
                        .opacity(showControls ? 1 : 0)
                        .allowsHitTesting(showControls)
                        .accessibilityHidden(!showControls)
                    }
                }

                if showDetails {
                    ScrollView {
                        if isRecording {
                            EpisodeDetails(entry: entry, progress: history.progress(for: entry), expanded: true)
                                .padding(20)
                        } else {
                            TimelineView(.periodic(from: .now, by: 15)) { context in
                                LiveProgramDetails(channel: entry, program: currentProgram(at: context.date))
                                    .padding(20)
                                    .background(TabloStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                                    .padding(12)
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .background(TabloStyle.background)
                }
            }
        }
        .ignoresSafeArea(.container, edges: landscape ? .all : [])
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(entry.title)
        .tabloBars()
        .toolbar(landscape ? .hidden : .visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden(landscape)
        .task(id: controlTimeout) {
            guard let timeout = controlTimeout else { return }
            do { try await Task.sleep(for: .seconds(5)) }
            catch { return }
            guard controlTimeout == timeout else { return }
            setControlsVisible(false)
        }
        .alert("Resume Playback?", isPresented: $resumePrompt) {
            Button("Continue from \(playbackTimestamp(history.progress(for: entry).position))") {
                playbackStart = history.progress(for: entry).position
            }
            Button("Start from Beginning") { playbackStart = 0 }
            Button("Cancel", role: .cancel) { dismiss() }
        } message: {
            Text(entry.subtitle ?? entry.title)
        }
        .task {
            guard playbackStart == nil, !resumePrompt else { return }
            let progress = history.progress(for: entry)
            if isRecording, !progress.watched, progress.position >= 3 {
                resumePrompt = true
            } else {
                playbackStart = 0
            }
        }
        .task(id: playbackStart) {
            if let playbackStart { await start(at: playbackStart) }
        }
        .task(id: player != nil) {
            guard player != nil else { return }
            while !Task.isCancelled {
                updateNowPlaying()
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
                saveProgress()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { saveProgress() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { notification in
            guard isRecording, let item = notification.object as? AVPlayerItem, item === player?.currentItem else { return }
            finished = true
            history.save(.init(position: 0, watched: true), for: entry)
        }
        .onDisappear {
            saveProgress()
            observation = nil
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            if player != nil {
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            player = nil
        }
    }

    private func setControlsVisible(_ visible: Bool) {
        withAnimation(.easeInOut(duration: 0.22)) { showControls = visible }
        controlTimeout = visible ? UUID() : nil
    }

    private func currentProgram(at date: Date) -> PlaybackProgram? {
        programs.first { $0.start <= date && $0.end > date }
    }

    private static let nowPlayingArtwork: MPMediaItemArtwork? = {
        guard let image = UIImage(named: "NowPlayingArtwork") else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }()

    private func updateNowPlaying() {
        guard let player else { return }
        let program = currentProgram(at: Date())
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: program?.title ?? entry.subtitle ?? entry.title,
            MPMediaItemPropertyArtist: program == nil && entry.subtitle == nil ? "OTAirloom" : entry.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: !isRecording,
            MPNowPlayingInfoPropertyPlaybackRate: player.rate
        ]
        if let artwork = Self.nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = artwork }
        if isRecording {
            let elapsed = player.currentTime().seconds
            if elapsed.isFinite { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0, elapsed) }
            if let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0 {
                info[MPMediaItemPropertyPlaybackDuration] = duration
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func saveProgress() {
        guard isRecording, !finished, let player else { return }
        let position = player.currentTime().seconds
        guard position.isFinite, position >= 3 else { return }
        history.save(.init(position: position.rounded(.down), watched: false), for: entry)
    }

    private func start(at position: Double) async {
        status = nil
        do {
            let url = try await TabloClient().playlist(for: entry.path)
            try Task.checkCancellation()
            let item = AVPlayerItem(url: url)
            let playback = AVPlayer(playerItem: item)
            if position > 0 {
                let time = CMTime(seconds: position, preferredTimescale: 600)
                guard await playback.seek(to: time) else {
                    if !Task.isCancelled { status = "Couldn’t resume this recording." }
                    return
                }
                try Task.checkCancellation()
            }
            let audioSession = AVAudioSession.sharedInstance()
            do {
                try audioSession.setCategory(.playback, mode: .moviePlayback)
                try audioSession.setActive(true)
            } catch {
                status = "Couldn’t start audio. Go back and try again."
                return
            }
            player = playback
            observation = item.observe(\.status, options: [.initial, .new]) { item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor in
                    status = "The stream couldn’t play. Go back and try again."
                }
            }
            playback.play()
        } catch {
            guard !Task.isCancelled else { return }
            status = "Couldn’t open the stream. Check the DVR connection and tuner availability."
        }
    }
}

#endif

enum TabloStyle {
    static let accent = Color(red: 0.52, green: 0.81, blue: 1)
    static let header = Color(red: 0.10, green: 0.28, blue: 0.44)
    static let background = Color(red: 0.05, green: 0.09, blue: 0.14)
    static let surface = Color(red: 0.09, green: 0.16, blue: 0.24)
    static let tabBar = Color(red: 0.03, green: 0.06, blue: 0.10)
}

#if os(iOS)
extension View {
    func tabloList() -> some View {
        scrollContentBackground(.hidden)
            .background(TabloStyle.background.ignoresSafeArea())
            .tabloBars()
    }

    func tabloBars() -> some View {
        navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(TabloStyle.header, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(TabloStyle.tabBar, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
    }
}

#endif
