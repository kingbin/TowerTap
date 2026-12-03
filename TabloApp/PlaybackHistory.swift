import SwiftUI

@Observable
@MainActor
final class PlaybackHistory {
    struct Progress: Codable, Equatable {
        let position: Double
        let watched: Bool
    }

    private let key = "tablo.playbackHistory.v1"
    private var checkpoints: [String: Progress]

    init() {
        let data = UserDefaults.standard.data(forKey: key)
        checkpoints = data.flatMap { try? JSONDecoder().decode([String: Progress].self, from: $0) } ?? [:]
    }

    func progress(for entry: Entry) -> Progress {
        if let local = checkpoints[entry.path] { return local }
        let position = entry.userInfo?.position ?? 0
        let duration = entry.videoDetails?.duration ?? .infinity
        return Progress(
            position: position.isFinite && position > 0 && position < duration ? position : 0,
            watched: entry.userInfo?.watched == true
        )
    }

    func save(_ progress: Progress, for entry: Entry) {
        guard entry.path.hasPrefix("/recordings/"), checkpoints[entry.path] != progress else { return }
        checkpoints[entry.path] = progress
        if let data = try? JSONEncoder().encode(checkpoints) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct EpisodeDetails: View {
    let entry: Entry
    let progress: PlaybackHistory.Progress
    let expanded: Bool

    private var runtime: String? {
        let seconds = entry.videoDetails?.duration ?? Double(entry.airingDetails?.duration ?? 0)
        guard seconds.isFinite, seconds > 0 else { return nil }
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        return minutes.isMultiple(of: 60) ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    private var episodeNumber: String? {
        let season = entry.recordedSeason ?? 0
        let episode = entry.episode?.number ?? 0
        return [season > 0 ? "Season \(season)" : nil, episode > 0 ? "Episode \(episode)" : nil]
            .compactMap { $0 }.joined(separator: " · ").nonEmpty
    }

    private var originalDate: String? {
        guard let raw = entry.episode?.origAirDate else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        return parser.date(from: raw)?.formatted(date: .abbreviated, time: .omitted)
    }

    private var recordingDate: String? {
        entry.recordedAt?.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(entry.subtitle ?? entry.title)
                .font(expanded ? .title2.weight(.semibold) : .headline)
            if expanded, entry.subtitle != nil {
                Text(entry.title).foregroundStyle(.secondary)
            }
            if let summary = [episodeNumber, runtime].compactMap({ $0 }).joined(separator: " · ").nonEmpty {
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
            }
            if let originalDate {
                Text("Originally aired \(originalDate)").font(.caption).foregroundStyle(.secondary)
            }
            if let recordingDate {
                let channel = entry.airingDetails?.channel?.channel
                let station = channel?.callSign ?? channel?.name
                Text(["Recorded \(recordingDate)", station].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if progress.watched {
                Label("Watched", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(TabloStyle.accent)
            } else if progress.position >= 3 {
                Label("In progress · \(playbackTimestamp(progress.position))", systemImage: "clock")
                    .font(.caption).foregroundStyle(TabloStyle.accent)
            }
            if expanded, let summary = entry.episode?.description?.nonEmpty {
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

func playbackTimestamp(_ position: Double) -> String {
    let seconds = Int(position)
    if seconds >= 3_600 { return String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60) }
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
