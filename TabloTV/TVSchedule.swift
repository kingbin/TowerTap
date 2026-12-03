import SwiftUI

struct TVAiring: Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let recording: RecordingTarget
}

@Observable
@MainActor
final class TVLineup {
    private(set) var channels: [Entry] = []
    private(set) var programs: [String: [TVAiring]] = [:]
    private(set) var loading = false
    private(set) var error: String?
    private var loadedAt: Date?
    private let client = TabloClient()

    func load(force: Bool = false) async {
        guard !loading, force || (loadedAt.map { Date().timeIntervalSince($0) > 900 } ?? true) else { return }
        loading = true
        error = nil
        defer { loading = false }

        do {
            let channelPaths: [String] = try await client.fetch("/guide/channels")
            var lineup: [Entry] = []
            for offset in stride(from: 0, to: channelPaths.count, by: 25) {
                let page = Array(channelPaths[offset..<min(offset + 25, channelPaths.count)])
                let batch: [String: Entry?] = try await client.batch(page)
                lineup += page.compactMap { batch[$0] ?? nil }
            }
            try Task.checkCancellation()
            channels = lineup

            let now = Date()
            let until = now.addingTimeInterval(10_800)
            let paths: [String] = try await client.fetch("/guide/airings", timeout: 35)
            let iso = ISO8601DateFormatter()
            let minutes = DateFormatter()
            minutes.locale = Locale(identifier: "en_US_POSIX")
            minutes.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
            var result: [String: [TVAiring]] = [:]

            for offset in stride(from: 0, to: paths.count, by: 30) {
                let page = Array(paths[offset..<min(offset + 30, paths.count)])
                let batch = try await client.guideAirings(for: page)
                try Task.checkCancellation()
                var starts: [Date] = []

                for airing in batch {
                    guard let details = airing.airingDetails, let raw = details.datetime,
                          let start = iso.date(from: raw) ?? minutes.date(from: raw) else { continue }
                    starts.append(start)
                    guard start < until, let length = details.duration, length > 0,
                          let channel = details.channel, let title = details.showTitle, !title.isEmpty else { continue }
                    let end = start.addingTimeInterval(Double(length))
                    guard end > now else { continue }
                    result[channel.path, default: []].append(TVAiring(
                        id: airing.id, title: title, start: start, end: end,
                        recording: RecordingTarget(airing: airing, title: title, end: end)
                    ))
                }
                programs = result.mapValues { $0.sorted { $0.start < $1.start } }
                if !starts.isEmpty, starts.allSatisfy({ $0 >= until }) { break }
            }
            loadedAt = now
        } catch {
            if !Task.isCancelled {
                self.error = channels.isEmpty ? "Couldn’t load the channel lineup." : "Couldn’t finish loading the guide."
            }
        }
    }
}

struct TVSchedule: View {
    let title: String
    let showsUpcoming: Bool
    @Environment(TVLineup.self) private var lineup
    @State private var playing: Entry?

    var body: some View {
        NavigationStack {
            TVPage(title: title) {
                if showsUpcoming {
                    LazyVStack(spacing: 18) {
                        ForEach(lineup.channels) { channel in
                            guideRow(channel)
                        }
                    }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 26), count: 4), spacing: 24) {
                        ForEach(lineup.channels) { channel in
                            Button {
                                playing = channel
                            } label: {
                                channelLabel(channel, showProgram: true)
                                    .frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
                                    .padding(20)
                            }
                            .buttonStyle(.card)
                        }
                    }
                }

                TVLoadStatus(loading: lineup.loading, error: lineup.error,
                             empty: lineup.channels.isEmpty ? "No channels found." : nil) {
                    await lineup.load(force: true)
                }
            }
            .fullScreenCover(item: $playing) { TVPlayback(entry: $0) }
            .task { await lineup.load() }
        }
    }

    private func guideRow(_ channel: Entry) -> some View {
        HStack(spacing: 20) {
            Button {
                playing = channel
            } label: {
                channelLabel(channel, showProgram: false)
                    .frame(width: 220, height: 95, alignment: .leading)
                    .padding(.horizontal, 18)
            }
            .buttonStyle(.card)

            let now = Date()
            let programs = (lineup.programs[channel.path] ?? []).filter { $0.end > now }.prefix(3)
            ForEach(programs) { program in
                NavigationLink {
                    TVProgram(channel: channel, program: program)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(program.start <= now ? "On now" : program.start.formatted(.dateTime.hour().minute()))
                            .font(.caption)
                            .foregroundStyle(TabloStyle.accent)
                        Text(program.title).font(.headline).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 95, alignment: .leading)
                    .padding(.horizontal, 18)
                }
                .buttonStyle(.card)
            }
            Spacer(minLength: 0)
        }
        .focusSection()
    }

    private func channelLabel(_ channel: Entry, showProgram: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(channel.title).font(.headline)
            if showProgram,
               let program = lineup.programs[channel.path]?.first(where: { $0.start <= Date() && $0.end > Date() }) {
                Text(program.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

private struct TVProgram: View {
    let channel: Entry
    let program: TVAiring
    @State private var playing: Entry?
    @State private var saving = false
    @State private var scheduled = false
    @State private var seriesScheduled = false
    @State private var status: String?

    var body: some View {
        TVPage(title: program.title) {
            Text("\(channel.title)  ·  \(program.start.formatted(.dateTime.weekday(.wide).hour().minute()))")
                .foregroundStyle(.secondary)
            HStack(spacing: 24) {
                Button("Watch Live") { playing = channel }
                if program.recording.canRecordAiring, program.end > Date() {
                    Button(scheduled || program.recording.isScheduled ? "Airing Scheduled" : "Record This Airing") {
                        Task { await save(series: nil) }
                    }
                    .disabled(saving || scheduled || program.recording.isScheduled)
                }
                if let series = program.recording.validSeriesPath {
                    Button(seriesScheduled ? "Series Scheduled" : "Record Series (All Episodes)") {
                        Task { await save(series: series) }
                    }
                    .disabled(saving || seriesScheduled)
                }
            }
            if let status { Text(status).foregroundStyle(.secondary) }
        }
        .fullScreenCover(item: $playing) { TVPlayback(entry: $0) }
    }

    private func save(series: String?) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let client = TabloClient()
        do {
            if let series {
                let result = try await client.scheduleSeries(series)
                seriesScheduled = (result.schedule?.rule ?? result.scheduleRule) == "all"
                status = seriesScheduled ? "The Tablo will record all episodes." : "The Tablo didn’t confirm the series rule."
            } else if program.end > Date() {
                let result = try await client.scheduleAiring(program.id)
                scheduled = result.schedule?.isRecording == true
                status = scheduled ? "This airing is scheduled." : "The Tablo didn’t confirm scheduling. Check for conflicts."
            } else {
                status = "This airing has already ended."
            }
        } catch {
            status = "Couldn’t confirm the recording. Check your DVR schedule before retrying."
        }
    }
}
