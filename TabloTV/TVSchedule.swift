import SwiftUI

@Observable
@MainActor
final class TVLineup {
    private(set) var channels: [Entry] = []
    private(set) var programs: [String: [PlaybackProgram]] = [:]
    private(set) var loading = false
    private(set) var error: String?
    var lastTunedChannelPath: String?
    private var loadedAt: Date?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    private let client = TabloClient()

    func load(force: Bool = false) async {
        if let loadTask {
            await loadTask.value
            return
        }
        guard !Task.isCancelled, force || (loadedAt.map { Date().timeIntervalSince($0) > 900 } ?? true) else { return }
        loading = true
        error = nil
        // Live TV and Guide share this load, even when either tab disappears.
        let task = Task { await fetchLineup() }
        loadTask = task
        await task.value
    }

    func cancel() {
        loadTask?.cancel()
    }

    private func fetchLineup() async {
        defer {
            loading = false
            loadTask = nil
        }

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
            let until = now.addingTimeInterval(6 * 3_600)
            let paths: [String] = try await client.fetch("/guide/airings", timeout: 35)
            let iso = ISO8601DateFormatter()
            let minutes = DateFormatter()
            minutes.locale = Locale(identifier: "en_US_POSIX")
            minutes.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
            var result: [String: [PlaybackProgram]] = [:]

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
                    guard end > now.addingTimeInterval(-1_800) else { continue }
                    result[channel.path, default: []].append(PlaybackProgram(
                        title: title, start: start, end: end, episode: airing.episode,
                        recording: RecordingTarget(airing: airing, title: title, end: end)
                    ))
                }
                programs = result.mapValues { $0.sorted { $0.start < $1.start } }
                if !starts.isEmpty, starts.allSatisfy({ $0 >= until }) { break }
            }
            try Task.checkCancellation()
            if paths.isEmpty { programs = [:] }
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
    @Environment(TVLineup.self) private var lineup
    @State private var playing: Entry?
    @State private var selectedProgram: ProgramSelection?
    private let pagePadding: CGFloat = 24

    private struct ProgramSelection {
        let channel: Entry
        let program: PlaybackProgram
    }

    var body: some View {
        NavigationStack {
            GeometryReader { viewport in
                VStack(alignment: .leading, spacing: 16) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    if !lineup.channels.isEmpty {
                        Text("Select a program to watch live or record. Select a channel to tune directly.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if !lineup.channels.isEmpty {
                                TVLiveGrid(width: max(400, viewport.size.width - pagePadding * 2),
                                           tune: tune) { channel, program in
                                    selectedProgram = ProgramSelection(channel: channel, program: program)
                                }
                            }

                            TVLoadStatus(loading: lineup.loading, error: lineup.error,
                                         empty: lineup.channels.isEmpty ? "No channels found." : nil) {
                                await lineup.load(force: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.hidden)
                }
                .padding(.horizontal, pagePadding)
                .padding(.top, 24)
                .background(TabloStyle.background.ignoresSafeArea())
            }
            .ignoresSafeArea(.container, edges: .horizontal)
            .navigationDestination(isPresented: Binding(
                get: { selectedProgram != nil },
                set: { if !$0 { selectedProgram = nil } }
            )) {
                if let selectedProgram {
                    TVProgram(channel: selectedProgram.channel, program: selectedProgram.program, tune: tune)
                }
            }
            .fullScreenCover(item: $playing) { TVPlayback(entry: $0) }
            .task { await lineup.load() }
        }
    }

    private func tune(_ channel: Entry) {
        lineup.lastTunedChannelPath = channel.path
        playing = channel
    }
}

private struct TVLiveGrid: View {
    private struct Tile: Identifiable {
        let program: PlaybackProgram
        let gap: CGFloat
        let width: CGFloat

        var id: String { program.id }
    }

    private let slots = 12
    private let slotSeconds: TimeInterval = 1_800
    private let railWidth: CGFloat = 154
    private let rowHeight: CGFloat = 66
    private let headerHeight: CGFloat = 42
    private let rowGap: CGFloat = 3

    @Environment(TVLineup.self) private var lineup
    @FocusState private var focusedTile: String?
    let width: CGFloat
    let tune: (Entry) -> Void
    let showProgram: (Entry, PlaybackProgram) -> Void

    private var visibleTimelineWidth: CGFloat { width - railWidth }
    private var slotWidth: CGFloat { visibleTimelineWidth / 6 }
    private var timelineWidth: CGFloat { slotWidth * CGFloat(slots) }
    private var timelineHeight: CGFloat {
        headerHeight + CGFloat(lineup.channels.count) * (rowHeight + rowGap)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate
            let start = Date(timeIntervalSinceReferenceDate: floor(seconds / slotSeconds) * slotSeconds)
            let end = start.addingTimeInterval(Double(slots) * slotSeconds)

            HStack(alignment: .top, spacing: 0) {
                channelRail(start)
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        timeRuler(start)
                        ForEach(lineup.channels) { channel in
                            programLane(channel, start: start, end: end, now: context.date)
                                .padding(.bottom, rowGap)
                        }
                    }
                    .frame(width: timelineWidth, height: timelineHeight, alignment: .topLeading)
                    .overlay(alignment: .topLeading) {
                        nowIndicator(at: context.date, start: start)
                    }
                }
                .scrollIndicators(.hidden)
                .frame(width: visibleTimelineWidth, height: timelineHeight)
            }
            .onChange(of: focusedTile) { previous, next in
                guard previous == nil, let next,
                      let preferred = preferredTile(now: Date(), start: start, end: end),
                      preferred != next else { return }
                focusedTile = preferred
            }
            .focusSection()
            .focusEffectDisabled()
        }
    }

    private func preferredTile(now: Date, start: Date, end: Date) -> String? {
        func currentTile(on channel: Entry) -> String? {
            tiles(for: channel, start: start, end: end)
                .first { $0.program.start <= now && now < $0.program.end }?.id
        }

        if let channel = lineup.channels.first(where: { $0.path == lineup.lastTunedChannelPath }) {
            return currentTile(on: channel) ?? channel.path
        }
        return lineup.channels.lazy.compactMap(currentTile).first ?? lineup.channels.first?.path
    }

    private func channelRail(_ start: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(start.formatted(.dateTime.weekday(.abbreviated)))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .frame(width: railWidth, height: headerHeight, alignment: .leading)
            ForEach(lineup.channels) { channel in
                let isFocused = focusedTile == channel.path
                focusableCell(id: channel.path, action: { tune(channel) }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(channel.channelNumber ?? "TV")
                            .font(.headline.monospacedDigit())
                        Text(channel.channel?.callSign ?? channel.channelName ?? "")
                            .font(.caption2)
                            .lineLimit(1)
                            .foregroundStyle(isFocused ? TabloStyle.background : .secondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(width: railWidth - 4, height: rowHeight, alignment: .leading)
                    .foregroundStyle(isFocused ? TabloStyle.background : .white)
                    .background(isFocused ? TabloStyle.accent : TabloStyle.surface, in: RoundedRectangle(cornerRadius: 6))
                }
                .accessibilityLabel(channel.title)
                .accessibilityHint("Watch this channel live")
                .padding(.bottom, rowGap)
            }
        }
        .frame(width: railWidth, alignment: .leading)
        .background(TabloStyle.background)
    }

    private func timeRuler(_ start: Date) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<slots, id: \.self) { slot in
                Text(start.addingTimeInterval(Double(slot) * slotSeconds), format: .dateTime.hour().minute())
                    .padding(.leading, 10)
                    .frame(width: slotWidth, alignment: .leading)
            }
        }
        .font(.caption.weight(.semibold).monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(height: headerHeight)
        .accessibilityAddTraits(.isHeader)
    }

    private func nowIndicator(at now: Date, start: Date) -> some View {
        VStack(spacing: 0) {
            Circle().fill(.orange).frame(width: 10, height: 10)
            Rectangle().fill(.orange).frame(width: 3, height: timelineHeight - headerHeight + 4)
        }
        .offset(x: position(now, from: start) - 5, y: headerHeight - 14)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func programLane(_ channel: Entry, start: Date, end: Date, now: Date) -> some View {
        let tiles = tiles(for: channel, start: start, end: end)
        return ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                ForEach(0..<slots, id: \.self) { _ in
                    Rectangle()
                        .fill(TabloStyle.surface.opacity(0.42))
                        .padding(.trailing, 2)
                        .frame(width: slotWidth)
                }
            }
            .accessibilityHidden(true)

            if tiles.isEmpty {
                Text(lineup.loading ? "Loading listings…" : lineup.error == nil ? "No listings" : "Listings unavailable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 10)
            }

            HStack(spacing: 0) {
                ForEach(tiles) { tile in
                    Color.clear.frame(width: tile.gap)
                    programButton(tile, channel: channel, now: now)
                }
            }
        }
        .frame(width: timelineWidth, height: rowHeight, alignment: .leading)
    }

    private func programButton(_ tile: Tile, channel: Entry, now: Date) -> some View {
        let selected = focusedTile == tile.id
        let isLive = tile.program.start <= now && tile.program.end > now
        return focusableCell(id: tile.id, action: { showProgram(channel, tile.program) }) {
            Text(tile.program.title)
                .font(.system(size: 25, weight: isLive || selected ? .semibold : .medium))
                .lineLimit(2)
                .padding(.horizontal, min(10, tile.width / 4))
                .frame(width: max(1, tile.width - 3), height: rowHeight, alignment: .leading)
                .clipped()
                .foregroundStyle(selected ? TabloStyle.background : .white)
                .background(selected ? TabloStyle.accent : TabloStyle.surface, in: RoundedRectangle(cornerRadius: 6))
        }
        .onPlayPauseCommand { showProgram(channel, tile.program) }
        .frame(width: tile.width, alignment: .leading)
        .accessibilityLabel("\(tile.program.title), \(channel.title)")
        .accessibilityValue(tile.program.start.formatted(.dateTime.hour().minute()))
        .accessibilityHint("Open program and recording options")
    }

    private func focusableCell<Label: View>(
        id: String, action: @escaping () -> Void, @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label().contentShape(Rectangle())
        }
            .buttonStyle(GridCellButtonStyle())
            .focusEffectDisabled()
            .focused($focusedTile, equals: id)
    }

    private struct GridCellButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .opacity(configuration.isPressed ? 0.8 : 1)
                .focusEffectDisabled()
        }
    }

    private func tiles(for channel: Entry, start: Date, end: Date) -> [Tile] {
        var edge = start
        var result: [Tile] = []
        for program in lineup.programs[channel.path] ?? [] {
            let leading = max(edge, program.start)
            let trailing = min(end, program.end)
            guard trailing > leading else { continue }
            let width = position(trailing, from: leading)
            guard width >= 12 else { continue }
            result.append(Tile(program: program, gap: position(leading, from: edge), width: width))
            edge = trailing
        }
        return result
    }

    private func position(_ date: Date, from start: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(start) / slotSeconds) * slotWidth
    }
}

private struct TVProgram: View {
    let channel: Entry
    let program: PlaybackProgram
    let tune: (Entry) -> Void
    @State private var saving = false
    @State private var scheduled = false
    @State private var seriesScheduled = false
    @State private var status: String?

    var body: some View {
        TVPage(title: program.title) {
            VStack(alignment: .leading, spacing: 12) {
                if let episodeTitle = program.episode?.title, !episodeTitle.isEmpty, episodeTitle != program.title {
                    Text(episodeTitle).font(.title2.weight(.semibold))
                }
                let isLive = program.start <= Date() && Date() < program.end
                Text(isLive ? "On now · \(channel.title)" :
                     "\(channel.title) · \(program.start.formatted(.dateTime.weekday(.wide).hour().minute()))")
                    .foregroundStyle(TabloStyle.accent)
                let metadata = [
                    program.episodeNumber,
                    "\(program.runningTimeMinutes) min",
                    program.originalAirDate.map { "First aired \($0)" }
                ].compactMap { $0 }
                Text(metadata.joined(separator: " · ")).foregroundStyle(.secondary)
            }
            HStack(spacing: 24) {
                if program.start <= Date() && program.end > Date() {
                    Button("Watch Live") { tune(channel) }
                }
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
            if let synopsis = program.episode?.description, !synopsis.isEmpty {
                Text(synopsis)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 1050, alignment: .leading)
            }
        }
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
