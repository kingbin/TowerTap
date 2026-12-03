import SwiftUI

struct RecordingSchedule: Decodable {
    let state: String?
    let rule: String?

    var isRecording: Bool { state == "scheduled" || state == "recording" }
}

struct RecordingTarget {
    let airingPath: String
    let seriesPath: String?
    let isScheduled: Bool
    let title: String
    let end: Date

    init(airing: GuideAiring, title: String, end: Date) {
        airingPath = airing.path
        seriesPath = airing.seriesPath
        isScheduled = airing.schedule?.isRecording == true
        self.title = title
        self.end = end
    }

    var canRecordAiring: Bool {
        airingPath.wholeMatch(of: /\/guide\/(series\/episodes|movies\/airings|sports\/events|programs\/airings)\/[0-9]+/) != nil
    }

    var validSeriesPath: String? {
        guard let seriesPath,
              seriesPath.wholeMatch(of: /\/guide\/series\/[0-9]+/) != nil
        else { return nil }
        return seriesPath
    }
}

extension TabloClient {
    struct ScheduleResponse: Decodable {
        let schedule: RecordingSchedule?
        let scheduleRule: String?
    }

    func scheduleAiring(_ path: String) async throws -> ScheduleResponse {
        try await fetch(path, method: "PATCH", body: JSONEncoder().encode(["scheduled": true]))
    }

    func scheduleSeries(_ path: String) async throws -> ScheduleResponse {
        try await fetch(path, method: "PATCH", body: JSONEncoder().encode(["schedule": "all"]))
    }
}

#if os(iOS)
extension View {
    func recordingMenu(_ target: RecordingTarget, visibleButton: Bool = false) -> some View {
        modifier(RecordingMenu(target: target, visibleButton: visibleButton))
    }
}

private struct RecordingMenu: ViewModifier {
    let target: RecordingTarget
    let visibleButton: Bool
    @State private var saving = false
    @State private var airingScheduled = false
    @State private var seriesScheduled = false
    @State private var feedback: String?

    func body(content: Content) -> some View {
        Group {
            if visibleButton {
                Menu { actions } label: { content }
            } else {
                content.contextMenu { actions }
            }
        }
            .alert(target.title, isPresented: Binding(
                get: { feedback != nil },
                set: { if !$0 { feedback = nil } }
            )) {
                Button("OK", role: .cancel) { feedback = nil }
            } message: {
                Text(feedback ?? "")
            }
    }

    @ViewBuilder
    private var actions: some View {
        if target.end > Date() && target.canRecordAiring {
            let scheduled = target.isScheduled || airingScheduled
            Button {
                Task { await recordAiring() }
            } label: {
                Label(scheduled ? "Airing Scheduled" : "Record This Airing",
                      systemImage: scheduled ? "checkmark" : "record.circle")
            }
            .disabled(saving || scheduled)
        }
        if let seriesPath = target.validSeriesPath {
            Button {
                Task { await recordSeries(seriesPath) }
            } label: {
                Label(seriesScheduled ? "Series Scheduled" : "Record Series (All Episodes)",
                      systemImage: seriesScheduled ? "checkmark" : "rectangle.stack.badge.plus")
            }
            .disabled(saving || seriesScheduled)
        }
    }

    private func recordAiring() async {
        guard !saving, !airingScheduled, !target.isScheduled, target.canRecordAiring else { return }
        guard target.end > Date() else {
            feedback = "This airing has already ended."
            return
        }

        saving = true
        defer { saving = false }

        do {
            let result = try await TabloClient().scheduleAiring(target.airingPath)
            if result.schedule?.isRecording == true {
                airingScheduled = true
                feedback = result.schedule?.state == "recording" ? "Recording started." : "This airing is scheduled."
            } else if result.schedule?.state == "conflicted" {
                feedback = "The Tablo reports a recording conflict for this airing."
            } else {
                feedback = "The Tablo didn’t confirm that this airing was scheduled."
            }
        } catch {
            feedback = "Couldn’t confirm the recording. Check your Tablo’s schedule before trying again."
        }
    }

    private func recordSeries(_ path: String) async {
        guard !saving, !seriesScheduled, path == target.validSeriesPath else { return }
        saving = true
        defer { saving = false }

        do {
            let result = try await TabloClient().scheduleSeries(path)
            if (result.schedule?.rule ?? result.scheduleRule) == "all" {
                seriesScheduled = true
                feedback = "The Tablo is set to record all episodes of this series."
            } else {
                feedback = "The Tablo didn’t confirm the series recording rule."
            }
        } catch {
            feedback = "Couldn’t confirm the series recording. Check your Tablo’s schedule before trying again."
        }
    }
}

#endif
