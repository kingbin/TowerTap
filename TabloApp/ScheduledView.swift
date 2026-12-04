import SwiftUI

struct ScheduledView: View {
    private enum Filter: String, CaseIterable {
        case all = "All"
        case conflicts = "Conflicts"
    }

    private struct Airing: Identifiable {
        let id: String
        let title: String
        let episode: String?
        let channel: String?
        let date: Date
        let conflicted: Bool
        let recording: Bool
    }

    @State private var filter: Filter = .all
    @State private var airings: [Airing] = []
    @State private var loading = false
    @State private var loaded = false
    @State private var failed = false
    #if os(tvOS)
    @FocusState private var focusedAiring: String?
    #endif

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    Button("Refresh Schedule") { Task { await load() } }
                        .disabled(loading)
                    if loading { ProgressView("Loading schedule…") }
                    if failed {
                        Text("Couldn’t load the latest schedule from your Tablo.")
                            .foregroundStyle(.secondary)
                    }
                }

                if loaded {
                    let visible = filter == .conflicts ? airings.filter(\.conflicted) : airings
                    if visible.isEmpty {
                        Text(filter == .conflicts ? "No recording conflicts." : "No upcoming recordings.")
                            .foregroundStyle(.secondary)
                    }
                    let grouped = Dictionary(grouping: visible) { Calendar.current.startOfDay(for: $0.date) }
                    ForEach(grouped.keys.sorted(), id: \.self) { day in
                        Section(day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) {
                            ForEach(grouped[day, default: []]) { airing in
                                #if os(tvOS)
                                airingRow(airing)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .background(focusedAiring == airing.id
                                                ? TabloStyle.header : TabloStyle.surface)
                                    .overlay {
                                        Rectangle().strokeBorder(TabloStyle.accent,
                                                                 lineWidth: focusedAiring == airing.id ? 3 : 0)
                                            .allowsHitTesting(false)
                                    }
                                    .focusable()
                                    .focused($focusedAiring, equals: airing.id)
                                    .focusEffectDisabled()
                                    .listRowBackground(Color.clear)
                                #else
                                airingRow(airing).listRowBackground(TabloStyle.surface)
                                #endif
                            }
                        }
                    }
                }
            }
            .navigationTitle("Scheduled")
            #if os(iOS)
            .tabloList()
            .refreshable { await load() }
            #endif
            .task { await load() }
        }
    }

    private func airingRow(_ airing: Airing) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(airing.title).font(.headline)
            if let episode = airing.episode { Text(episode).font(.subheadline) }
            Text([airing.date.formatted(date: .omitted, time: .shortened), airing.channel]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            if airing.conflicted {
                Label("Recording conflict", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if airing.recording {
                Label("Recording now", systemImage: "record.circle")
                    .foregroundStyle(TabloStyle.accent)
            }
        }
        .accessibilityElement(children: .combine)
        .padding(.vertical, 4)
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }

        do {
            let client = TabloClient()
            async let scheduledPaths: [String] = client.fetch("/guide/airings?state=scheduled")
            async let conflictPaths: [String] = client.fetch("/guide/airings?state=conflicted")
            let (scheduled, conflicts) = try await (scheduledPaths, conflictPaths)
            let conflictIDs = Set(conflicts)
            let paths = Array(Set(scheduled).union(conflictIDs)).sorted()
            let iso = ISO8601DateFormatter()
            let minutes = DateFormatter()
            minutes.locale = Locale(identifier: "en_US_POSIX")
            minutes.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
            var result: [Airing] = []

            for offset in stride(from: 0, to: paths.count, by: 30) {
                let page = Array(paths[offset..<min(offset + 30, paths.count)])
                let entries = try await client.guideAirings(for: page)
                for airing in entries {
                    guard let details = airing.airingDetails, let rawDate = details.datetime,
                          let date = iso.date(from: rawDate) ?? minutes.date(from: rawDate)
                    else { continue }
                    let recording = airing.schedule?.state == "recording"
                    let end = date.addingTimeInterval(Double(details.duration ?? 0))
                    guard recording || date >= Date() || end > Date() else { continue }

                    let episode = airing.episode?.title
                    let title = details.showTitle ?? episode ?? "Scheduled recording"
                    result.append(Airing(id: airing.id, title: title,
                                         episode: episode == title ? nil : episode,
                                         channel: details.channel?.title, date: date,
                                         conflicted: conflictIDs.contains(airing.id) || airing.schedule?.state == "conflicted",
                                         recording: recording))
                }
            }

            try Task.checkCancellation()
            airings = result.sorted {
                if $0.date != $1.date { return $0.date < $1.date }
                if $0.title != $1.title { return $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                return $0.id < $1.id
            }
            loaded = true
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
