import SwiftUI

struct PlaybackProgram: Identifiable {
    let title: String
    let start: Date
    let end: Date
    let episode: Entry.Episode?
    let recording: RecordingTarget

    var id: String { recording.airingPath }

    var episodeNumber: String? {
        let season = episode?.seasonNumber
        let number = episode?.number
        let labels = [
            season.flatMap { $0 > 0 ? "Season \($0)" : nil },
            number.flatMap { $0 > 0 ? "Episode \($0)" : nil }
        ].compactMap { $0 }
        return labels.isEmpty ? nil : labels.joined(separator: " · ")
    }

    var runningTimeMinutes: Int { max(1, Int(end.timeIntervalSince(start) / 60)) }

    var originalAirDate: String? {
        guard let date = episode?.origAirDate else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: date)?.formatted(date: .abbreviated, time: .omitted)
    }
}

#if os(iOS)
struct LiveProgramDetails: View {
    let channel: Entry
    let program: PlaybackProgram?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(program?.episode?.title ?? program?.title ?? channel.title)
                .font(.title2.weight(.semibold))
            if let program, program.episode?.title != nil {
                Text(program.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            if let number = program?.episodeNumber {
                Text(number).font(.subheadline).foregroundStyle(.secondary)
            }

            Label(program == nil ? channel.title : "On now · \(channel.title)", systemImage: "dot.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TabloStyle.accent)

            if let program {
                if program.recording.canRecordAiring || program.recording.validSeriesPath != nil {
                    Label(program.recording.isScheduled ? "Recording Scheduled" : "Record Options", systemImage: "record.circle")
                        .font(.subheadline.weight(.medium))
                        .recordingMenu(program.recording, visibleButton: true)
                }
                Divider()
                if let date = program.originalAirDate {
                    LabeledContent("First aired", value: date)
                }
                LabeledContent("Running time", value: "\(program.runningTimeMinutes) min")
                if let synopsis = program.episode?.description, !synopsis.isEmpty {
                    Text(synopsis).font(.body).padding(.top, 3)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
