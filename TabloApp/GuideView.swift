import SwiftUI

struct GuideAiring: Decodable, Identifiable {
    struct Details: Decodable {
        let datetime: String?
        let duration: Int?
        let showTitle: String?
        let channel: Entry?
    }

    let path: String
    let seriesPath: String?
    let airingDetails: Details?
    let schedule: RecordingSchedule?
    let episode: Entry.Episode?

    var id: String { path }
}

#if os(iOS)
struct GuideView: View {
    private struct Program: Identifiable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let channel: Entry
        let recording: RecordingTarget
        let episode: Entry.Episode?
    }

    @State private var paths: [String] = []
    @State private var programs: [Program] = []
    @State private var nextIndex = 0
    @State private var loading = false
    @State private var failed = false
    @State private var search = ""
    @State private var loadRequest = 0
    @State private var completedRequest = -1
    private let client = TabloClient()

    var body: some View {
        NavigationStack {
            List {
                ForEach(programs.filter(matchesSearch)) { program in
                    NavigationLink {
                        PlaybackView(entry: program.channel, programs: programs.filter { $0.channel.path == program.channel.path }.map {
                            PlaybackProgram(title: $0.title, start: $0.start, end: $0.end, episode: $0.episode, recording: $0.recording)
                        })
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(program.title).font(.headline)
                                if program.start <= Date(), program.end > Date() {
                                    Text("On now")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(TabloStyle.accent)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(TabloStyle.accent.opacity(0.13), in: Capsule())
                                }
                            }
                            Text(program.channel.title)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("\(program.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())) – \(program.end.formatted(.dateTime.hour().minute()))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)
                    }
                    .listRowBackground(TabloStyle.surface)
                    .accessibilityHint("Watch this channel live")
                    .recordingMenu(program.recording)
                }

                if loading {
                    ProgressView("Loading listings…")
                } else if failed {
                    Text("Couldn’t load more listings from your Tablo.")
                    Button("Retry") { loadRequest += 1 }
                } else if nextIndex < paths.count {
                    Button("Load more listings") { loadRequest += 1 }
                } else if programs.isEmpty {
                    Text("No current or upcoming listings were found.")
                }
            }
            .navigationTitle("Guide")
            .searchable(text: $search, prompt: "Search loaded listings")
            .tabloList()
            .task(id: loadRequest) {
                if completedRequest != loadRequest { await loadPage() }
            }
        }
    }

    private func matchesSearch(_ program: Program) -> Bool {
        search.isEmpty || program.title.localizedCaseInsensitiveContains(search)
            || program.channel.title.localizedCaseInsensitiveContains(search)
    }

    private func loadPage() async {
        loading = true
        failed = false
        defer { loading = false }

        let formatter = ISO8601DateFormatter()
        let minuteFormatter = DateFormatter()
        minuteFormatter.locale = Locale(identifier: "en_US_POSIX")
        minuteFormatter.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"

        do {
            if paths.isEmpty {
                paths = try await client.fetch("/guide/airings", timeout: 35)
                try Task.checkCancellation()
            }

            let pageEnd = min(nextIndex + 180, paths.count)
            while nextIndex < pageEnd {
                let batchEnd = min(nextIndex + 30, pageEnd)
                let airings = try await client.guideAirings(for: Array(paths[nextIndex..<batchEnd]))
                try Task.checkCancellation()
                let now = Date()
                let upcoming = airings.compactMap { airing -> Program? in
                    guard let details = airing.airingDetails,
                          let timestamp = details.datetime,
                          let start = formatter.date(from: timestamp) ?? minuteFormatter.date(from: timestamp),
                          let duration = details.duration, duration > 0,
                          let title = details.showTitle, !title.isEmpty,
                          let channel = details.channel
                    else { return nil }
                    let end = start.addingTimeInterval(TimeInterval(duration))
                    guard end > now else { return nil }
                    return Program(
                        id: airing.id, title: title, start: start, end: end, channel: channel,
                        recording: RecordingTarget(airing: airing, title: title, end: end), episode: airing.episode
                    )
                }
                let knownIDs = Set(programs.map(\.id))
                programs.append(contentsOf: upcoming.filter { !knownIDs.contains($0.id) })
                programs.sort { ($0.start, $0.channel.title, $0.id) < ($1.start, $1.channel.title, $1.id) }
                nextIndex = batchEnd
            }
            completedRequest = loadRequest
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

#endif
