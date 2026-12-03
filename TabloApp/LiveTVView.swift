import SwiftUI

#if os(iOS)
struct LiveTVView: View {
    private struct Program: Identifiable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let recording: RecordingTarget
    }

    private static let slotDuration: TimeInterval = 1_800
    private let slotWidth: CGFloat = 118
    private let slotCount = 8
    private let rowHeight: CGFloat = 60
    private let headerHeight: CGFloat = 38
    private let railWidth: CGFloat = 76
    private let client = TabloClient()

    @State private var channels: [Entry] = []
    @State private var schedule: [String: [Program]] = [:]
    @State private var windowStart = Date()
    @State private var loading = false
    @State private var message: String?

    private var windowEnd: Date { windowStart.addingTimeInterval(Double(slotCount) * Self.slotDuration) }
    private var gridWidth: CGFloat { CGFloat(slotCount) * slotWidth }

    var body: some View {
        NavigationStack {
            ScrollView {
                if !channels.isEmpty {
                    HStack(alignment: .top, spacing: 0) {
                        channelRail
                        ScrollView(.horizontal) {
                            timeline
                        }
                        .accessibilityLabel("Program schedule")
                    }
                }

                if loading {
                    ProgressView(channels.isEmpty ? "Loading channels…" : "Loading schedule…")
                        .padding()
                } else if let message {
                    VStack(spacing: 8) {
                        Text(message).foregroundStyle(.secondary)
                        Button("Retry") { Task { await reload() } }
                    }
                    .padding()
                } else if channels.isEmpty {
                    Text("No channels found.").foregroundStyle(.secondary).padding()
                }
            }
            .background(TabloStyle.background.ignoresSafeArea())
            .tabloBars()
            .navigationTitle("Live TV")
            .task { if channels.isEmpty || (schedule.isEmpty && message == nil) { await reload() } }
            .refreshable { await reload() }
        }
    }

    private var channelRail: some View {
        VStack(spacing: 0) {
            Text(windowStart.formatted(.dateTime.weekday(.abbreviated)))
                .font(.caption.weight(.semibold))
                .frame(width: railWidth, height: headerHeight)

            ForEach(channels) { channel in
                NavigationLink {
                    PlaybackView(entry: channel)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(channel.channelNumber ?? "TV")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                        Text(channel.channel?.callSign ?? channel.channelName ?? "")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(width: railWidth, height: rowHeight, alignment: .leading)
                    .background(alignment: .bottom) { Divider() }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(channel.title)
                .accessibilityHint("Watch live")
            }
        }
        .background(TabloStyle.background)
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(0..<slotCount, id: \.self) { index in
                    Text(windowStart.addingTimeInterval(Double(index) * Self.slotDuration), format: .dateTime.hour().minute())
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.leading, 8)
                        .frame(width: slotWidth, height: headerHeight, alignment: .leading)
                }
            }
            ForEach(channels) { channel in
                programRow(channel)
            }
        }
        .frame(width: gridWidth)
    }

    private func programRow(_ channel: Entry) -> some View {
        let programs = schedule[channel.path] ?? []
        return ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                ForEach(0..<slotCount, id: \.self) { _ in
                    Rectangle()
                        .fill(TabloStyle.surface.opacity(0.35))
                        .padding(.trailing, 1)
                        .frame(width: slotWidth)
                }
            }
            .padding(.bottom, 1)
            .accessibilityHidden(true)

            if programs.isEmpty {
                Text(loading ? "Loading listings…" : "No listings")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
            }

            ForEach(programs) { program in
                let from = max(program.start, windowStart)
                let until = min(program.end, windowEnd)
                let width = max(1, position(until) - position(from) - 2)
                NavigationLink {
                    PlaybackView(entry: channel)
                } label: {
                    Text(program.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                        .padding(.horizontal, 8)
                        .frame(width: width, height: rowHeight - 4, alignment: .leading)
                        .clipped()
                        .background(TabloStyle.surface, in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(program.title), \(channel.title)")
                .accessibilityValue(program.start.formatted(.dateTime.hour().minute()))
                .accessibilityHint("Watch this channel live")
                .recordingMenu(program.recording)
                .offset(x: position(from) + 1)
            }
        }
        .frame(width: gridWidth, height: rowHeight, alignment: .leading)
        .clipped()
    }

    private func position(_ date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(windowStart) / Self.slotDuration) * slotWidth
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        message = nil
        defer { loading = false }

        let now = Date().timeIntervalSinceReferenceDate
        let start = Date(timeIntervalSinceReferenceDate: floor(now / Self.slotDuration) * Self.slotDuration)
        let end = start.addingTimeInterval(Double(slotCount) * Self.slotDuration)
        if schedule.isEmpty { windowStart = start }
        let formatter = ISO8601DateFormatter()
        let minuteFormatter = DateFormatter()
        minuteFormatter.locale = Locale(identifier: "en_US_POSIX")
        minuteFormatter.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"

        do {
            let paths: [String] = try await client.fetch("/guide/channels")
            var lineup: [Entry] = []
            for offset in stride(from: 0, to: paths.count, by: 20) {
                let page = Array(paths[offset..<min(offset + 20, paths.count)])
                let entries: [String: Entry?] = try await client.batch(page)
                lineup += page.compactMap { entries[$0] ?? nil }
            }
            try Task.checkCancellation()
            channels = lineup

            let airings: [String] = try await client.fetch("/guide/airings", timeout: 35)
            var result: [String: [Program]] = [:]
            for offset in stride(from: 0, to: airings.count, by: 30) {
                let page = Array(airings[offset..<min(offset + 30, airings.count)])
                let entries = try await client.guideAirings(for: page)
                try Task.checkCancellation()
                var starts: [Date] = []
                for item in entries {
                    guard let details = item.airingDetails, let stamp = details.datetime,
                          let begins = formatter.date(from: stamp) ?? minuteFormatter.date(from: stamp)
                    else { continue }
                    starts.append(begins)
                    guard begins < end, let duration = details.duration, duration > 0,
                          let channel = details.channel, let title = details.showTitle, !title.isEmpty
                    else { continue }
                    let finishes = begins.addingTimeInterval(Double(duration))
                    guard finishes > start else { continue }
                    result[channel.path, default: []].append(Program(
                        id: item.id, title: title, start: begins, end: finishes,
                        recording: RecordingTarget(airing: item, title: title, end: finishes)
                    ))
                }
                if offset == 0 { windowStart = start }
                schedule = result
                if !starts.isEmpty, starts.allSatisfy({ $0 >= end }) { break }
            }
            if airings.isEmpty {
                windowStart = start
                schedule = [:]
            }
        } catch {
            if !Task.isCancelled {
                message = channels.isEmpty ? "Couldn’t load channels from your Tablo." : "Couldn’t finish loading the schedule."
            }
        }
    }
}

#endif
