#if os(iOS)
import AVKit
import SwiftUI

struct PlaybackSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = false
        controller.updatesNowPlayingInfoCenter = false
        controller.player = player
        controller.videoGravity = .resizeAspect
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}

struct PlaybackTransport: View {
    let player: AVPlayer
    let live: Bool
    let programStarts: [Date]
    let title: String
    let landscape: Bool
    let close: () -> Void
    let hide: () -> Void
    let interaction: (Bool) -> Void

    @State private var position = 0.0
    @State private var lower = 0.0
    @State private var upper = 0.0
    @State private var sessionStart: Double?
    @State private var initialLiveOffset: Double?
    @State private var clockAnchor: Date?
    @State private var scrubbing = false
    @State private var scrubbingPosition = 0.0
    @State private var playing = true
    @State private var captions: AVMediaSelectionGroup?
    @State private var captionsOn = false

    private var canSeek: Bool { upper - lower > 0.5 }
    private var atLiveEdge: Bool { live && initialLiveOffset != nil && upper - position <= 5 }
    private var relativeStart: Double { live ? sessionStart ?? lower : 0 }

    var body: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.76), .black.opacity(0.32), .black.opacity(0.8)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            Button(action: hide) {
                Rectangle().fill(.clear).contentShape(Rectangle())
            }
            .accessibilityLabel("Hide playback controls")

            HStack(spacing: landscape ? 36 : 19) {
                transportButton("gobackward.15", title: "Back 15 seconds") { seek(position - 15) }
                    .disabled(!canSeek)
                Button {
                    interaction(false)
                    if playing {
                        player.pause()
                    } else {
                        if !live, canSeek, upper - position < 0.5 { seek(lower) }
                        player.play()
                    }
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: landscape ? 32 : 27, weight: .semibold))
                        .frame(width: 64, height: 64)
                        .background(.black.opacity(0.36), in: Circle())
                }
                .accessibilityLabel(playing ? "Pause" : "Play")
                if live && atLiveEdge {
                    Color.clear.frame(width: 44, height: 44).allowsHitTesting(false)
                } else {
                    transportButton("goforward.30", title: "Forward 30 seconds") { seek(position + 30) }
                        .disabled(!canSeek)
                }
            }

            VStack(spacing: 0) {
                if landscape {
                    HStack {
                        Text(title).font(.headline).lineLimit(1)
                        Spacer()
                        transportButton("xmark", title: "Close player", action: close)
                    }
                }
                Spacer(minLength: 0)

                HStack {
                    Text(playbackTimestamp(max(0, (scrubbing ? scrubbingPosition : position) - relativeStart)))
                        .font(.caption.monospacedDigit())
                    Spacer()
                    if live {
                        Button(action: catchUp) {
                            Label("Live", systemImage: "circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(atLiveEdge ? Color.red.opacity(0.95) : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(.white.opacity(0.13), in: Capsule())
                        }
                        .disabled(!canSeek)
                        .accessibilityLabel("Go live")
                        .accessibilityValue(atLiveEdge ? "At live position" : "Behind live")
                    } else if canSeek {
                        Text(playbackTimestamp(upper))
                            .font(.caption.monospacedDigit())
                    }
                }

                timeline

                HStack(spacing: 8) {
                    Spacer()
                    AirPlayPicker(interaction: interaction)
                        .frame(width: 44, height: 32)
                        .accessibilityLabel("AirPlay")
                    if captions != nil {
                        Button(action: toggleCaptions) {
                            Image(systemName: captionsOn ? "captions.bubble.fill" : "captions.bubble")
                                .font(.system(size: 21, weight: .semibold))
                                .frame(width: 44, height: 32)
                        }
                        .accessibilityLabel(captionsOn ? "Turn captions off" : "Turn captions on")
                    }
                }
            }
            .padding(.horizontal, landscape ? 60 : 15)
            .padding(.vertical, landscape ? 8 : 5)
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .task {
            while !Task.isCancelled {
                updateTimeline()
                do { try await Task.sleep(for: .milliseconds(350)) }
                catch { return }
            }
        }
        .task {
            guard let item = player.currentItem,
                  let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  !group.options.isEmpty
            else { return }
            captions = group
            captionsOn = item.currentMediaSelection.selectedMediaOption(in: group) != nil
        }
    }

    private var timeline: some View {
        ZStack {
            Slider(value: Binding(
                get: { bounded(scrubbing ? scrubbingPosition : position) },
                set: { value in
                    if scrubbing { scrubbingPosition = value }
                    else { seek(value) }
                }
            ), in: lower...max(lower + 0.01, upper), onEditingChanged: scrubChanged)
            .disabled(!canSeek)
            .accessibilityLabel("Playback position")
            .accessibilityValue(playbackTimestamp(max(0, (scrubbing ? scrubbingPosition : position) - relativeStart)))

            if live, canSeek, let clockAnchor {
                GeometryReader { geometry in
                    let trackWidth = max(0, geometry.size.width - 28)
                    ForEach(Array(Set(programStarts)).sorted(), id: \.self) { start in
                        let mark = start.timeIntervalSince(clockAnchor)
                        if mark > lower, mark < upper {
                            Capsule()
                                .fill(.orange)
                                .frame(width: 3, height: 12)
                                .position(x: 14 + trackWidth * (mark - lower) / (upper - lower),
                                          y: geometry.size.height / 2)
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .frame(height: 33)
    }

    private func toggleCaptions() {
        interaction(false)
        guard let captions, let item = player.currentItem else { return }
        if captionsOn {
            item.select(nil, in: captions)
        } else if let option = captions.defaultOption ?? captions.options.first {
            item.select(option, in: captions)
        }
        captionsOn = item.currentMediaSelection.selectedMediaOption(in: captions) != nil
    }

    private func transportButton(_ icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button {
            interaction(false)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    private func updateTimeline() {
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        let time = player.currentTime().seconds
        guard time.isFinite, time >= 0 else { return }
        playing = player.timeControlStatus != .paused
        position = time

        if live {
            if sessionStart == nil, player.timeControlStatus == .playing {
                sessionStart = time
                clockAnchor = (item.currentDate() ?? Date()).addingTimeInterval(-time)
            }
            if let date = item.currentDate() { clockAnchor = date.addingTimeInterval(-time) }
            guard let start = sessionStart, let range = item.seekableTimeRanges.last?.timeRangeValue else { return }
            let head = range.start.seconds
            let tail = CMTimeRangeGetEnd(range).seconds
            guard head.isFinite, tail.isFinite else { return }
            if initialLiveOffset == nil { initialLiveOffset = max(0, tail - time) }
            let recommendation = item.recommendedTimeOffsetFromLive.seconds
            let offset = recommendation.isFinite && recommendation > 0 ? recommendation : initialLiveOffset ?? 0
            lower = max(start, head)
            upper = max(lower, tail - offset, time)
        } else {
            let duration = item.duration.seconds
            if duration.isFinite, duration > 0 { upper = duration }
        }
    }

    private func bounded(_ value: Double) -> Double { min(max(value, lower), upper) }

    private func scrubChanged(_ editing: Bool) {
        interaction(editing)
        if editing {
            scrubbingPosition = bounded(position)
            scrubbing = true
        } else {
            seek(scrubbingPosition)
            scrubbing = false
        }
    }

    private func seek(_ time: Double) {
        guard canSeek else { return }
        if !scrubbing { interaction(false) }
        let target = bounded(time)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        position = target
    }

    private func catchUp() {
        guard canSeek else { return }
        interaction(false)
        player.seek(to: .positiveInfinity)
        player.play()
        playing = true
    }
}
private struct AirPlayPicker: UIViewRepresentable {
    let interaction: (Bool) -> Void

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var interaction: (Bool) -> Void

        init(interaction: @escaping (Bool) -> Void) { self.interaction = interaction }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            interaction(true)
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            interaction(false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(interaction: interaction) }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.delegate = context.coordinator
        view.tintColor = .white
        view.activeTintColor = .systemCyan
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        context.coordinator.interaction = interaction
    }
}
#endif
