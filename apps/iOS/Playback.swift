import AVKit
import SwiftUI
import ZirconiaCore
import ZirconiaShared

struct CopyPosition: View {
    let title: String
    let path: String
    let fragment: () -> String
    @State private var copied = false
    var body: some View {
        Button(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "link") {
            UIPasteboard.general.string = "[[/\(path.wikiComponent)#\(fragment())]]"
            copied = true
        }
        .accessibilityIdentifier("preview.link")
        .sensoryFeedback(.success, trigger: copied) { _, active in active }
        .labelStyle(.iconOnly)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { copied = false }
        }
    }
}

@MainActor @Observable private final class Transport {
    private(set) var player = AVPlayer()
    private(set) var limits = 0.0...1.0
    private(set) var time = 0.0
    private(set) var playing = false
    private(set) var ready = false
    private(set) var failed = false
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var ended: NSObjectProtocol?
    @ObservationIgnored private var stalled: NSObjectProtocol?
    private(set) var interrupted = false
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var seeking: UUID?
    var progress: Double?
    var needsRetry: Bool { interrupted || (ready && failed) }
    private let timescale: CMTimeScale = 600
    private func clock(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: timescale) }

    func load(url: URL, target: MediaTarget, aspect: ((CGFloat) -> Void)?, resumeAt: Double? = nil) async {
        stop()
        if player.status == .failed { player = AVPlayer() }
        failed = false
        interrupted = false
        let asset = AVURLAsset(url: url)
        do {
            let (duration, playable) = try await asset.load(.duration, .isPlayable)
            guard !Task.isCancelled else { return }
            let start = target.start ?? 0
            let end = min(duration.seconds, target.stop ?? duration.seconds)
            guard playable, end.isFinite, start < end else {
                failed = true
                return
            }
            let item = AVPlayerItem(asset: asset)
            item.reversePlaybackEndTime = clock(start)
            item.forwardPlaybackEndTime = clock(end)
            status = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === item else { return }
                    self.failed = item.status == .failed
                    if item.status == .readyToPlay { self.ready = true }
                }
            }
            time = start
            limits = start...end
            player.automaticallyWaitsToMinimizeStalling = false
            player.replaceCurrentItem(with: item)
            ready = true
            player.actionAtItemEnd = .pause
            ended = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === item else { return }
                    self.time = self.limits.upperBound
                    self.playing = false
                }
            }
            stalled = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === item else { return }
                    self.interrupted = true
                    self.playing = false
                }
            }
            seek(resumeAt ?? start)
            observer = player.addPeriodicTimeObserver(forInterval: clock(0.18), queue: .main) { [weak self] instant in
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === item, !self.needsRetry,
                        self.seeking == nil, instant.seconds.isFinite
                    else { return }
                    self.time =
                        instant.seconds >= self.limits.upperBound - 0.03
                        ? self.limits.upperBound : self.clamped(instant.seconds)
                    self.playing = self.player.timeControlStatus != .paused
                    if self.playing && instant.seconds < self.limits.lowerBound - 0.05 {
                        self.seek(self.limits.lowerBound)
                    }
                }
            }
            if let aspect, let track = try await asset.loadTracks(withMediaType: .video).first {
                let (native, turn) = try await track.load(.naturalSize, .preferredTransform)
                let size = native.applying(turn)
                if !Task.isCancelled, size.height != 0 { aspect(abs(size.width / size.height)) }
            }
        } catch {
            if !Task.isCancelled && player.currentItem == nil { failed = true }
        }
    }
    private func clamped(_ value: Double) -> Double { min(limits.upperBound, max(limits.lowerBound, value)) }
    func finishScrubbing() {
        guard let position = progress else { return }
        // The thumb can settle just inside the track after the drag crosses
        // its edge. Snap only a small fraction of a second on release.
        let margin = min(0.05, (limits.upperBound - limits.lowerBound) * 0.025)
        if position >= limits.upperBound - margin {
            seek(limits.upperBound)
        } else if position <= limits.lowerBound + margin {
            seek(limits.lowerBound)
        } else {
            seek(position)
        }
        progress = nil
    }
    func seek(_ value: Double) {
        time = clamped(value)
        // A failed output device should not prevent inspecting a clip or
        // copying a time link. Ignore timestamps queued before this seek.
        guard !needsRetry else { return }
        let ticket = UUID()
        seeking = ticket
        player.seek(to: clock(time), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                if self?.seeking == ticket { self?.seeking = nil }
            }
        }
    }
    func toggle() {
        if player.timeControlStatus == .paused {
            if time >= limits.upperBound - 0.04 { seek(limits.lowerBound) }
            player.playImmediately(atRate: 1)
        } else {
            player.pause()
        }
        playing = player.timeControlStatus != .paused
    }
    func stop() {
        if let stalled { NotificationCenter.default.removeObserver(stalled) }
        stalled = nil
        if let ended { NotificationCenter.default.removeObserver(ended) }
        ended = nil
        status?.invalidate()
        status = nil
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = false
        progress = nil
        seeking = nil
        ready = false
    }
}

struct Playback: View {
    let url: URL
    let path: String
    let target: MediaTarget
    let video: Bool
    var aspect: ((CGFloat) -> Void)?
    @State private var audio = Transport()
    @Environment(\.layoutDirection) private var direction
    @State private var trackWidth: CGFloat = 0

    private var timeline: some View {
        Slider(
            value: Binding(get: { audio.progress ?? audio.time }, set: { audio.progress = $0 }),
            in: audio.limits
        ) { editing in
            if !editing { audio.finishScrubbing() }
        }
        .accessibilityLabel("Playback position")
        .accessibilityIdentifier("audio.slider")
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            trackWidth = $0
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            SpatialTapGesture().onEnded { tap in
                // Leave a thumb-sized target at each edge so either clip
                // boundary is reachable without dragging outside the player.
                guard trackWidth > 0 else { return }
                let inset = min(14, trackWidth / 4)
                let x = direction == .rightToLeft ? trackWidth - tap.location.x : tap.location.x
                let fraction = min(1, max(0, (x - inset) / (trackWidth - 2 * inset)))
                let span = audio.limits.upperBound - audio.limits.lowerBound
                audio.progress = audio.limits.lowerBound + Double(fraction) * span
                audio.finishScrubbing()
            })
    }

    var body: some View {
        ZStack {
            if video && audio.needsRetry {
                HStack {
                    Label("Playback interrupted", systemImage: "speaker.slash").lineLimit(2).font(.footnote)
                    Button("Retry") {
                        Task { await audio.load(url: url, target: target, aspect: video ? aspect : nil) }
                    }.buttonStyle(.glass).accessibilityIdentifier("media.retry")
                }
            } else if audio.failed && !audio.ready {
                FilePreview(url: url)
            } else if !audio.ready {
                ProgressView("Opening media…")
            } else if video {
                VideoPlayer(player: audio.player)
                    .overlay(alignment: .topLeading) {
                        link.buttonStyle(.glass).padding(10)
                    }.accessibilityIdentifier("video.player")
            } else {
                HStack(spacing: 10) {
                    Button(
                        audio.needsRetry ? "Retry Playback" : (audio.playing ? "Pause" : "Play"),
                        systemImage: audio.needsRetry ? "arrow.clockwise" : (audio.playing ? "pause.fill" : "play.fill")
                    ) {
                        if audio.needsRetry {
                            Task {
                                await audio.load(url: url, target: target, aspect: nil, resumeAt: audio.time)
                                if audio.ready && !audio.needsRetry { audio.toggle() }
                            }
                        } else {
                            audio.toggle()
                        }
                    }.labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
                        .accessibilityIdentifier("audio.play")
                    VStack(spacing: 0) {
                        timeline
                        HStack {
                            Text(timestamp(audio.progress ?? audio.time)).accessibilityIdentifier("audio.time")
                            Spacer()
                            if audio.needsRetry {
                                Text("Playback interrupted").lineLimit(1)
                                Spacer()
                            }
                            Text(timestamp(audio.limits.upperBound))
                        }.font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    }
                    link.buttonStyle(.glass)
                }
                .padding(.horizontal, 12).frame(maxWidth: 580, minHeight: 72)
                .background(Color(uiColor: .subtle), in: RoundedRectangle(cornerRadius: 21))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: target) { await audio.load(url: url, target: target, aspect: video ? aspect : nil) }
        .onDisappear { audio.stop() }
    }
    private var link: some View {
        CopyPosition(title: "Copy Timestamp Link", path: path) { "t=" + String(Int(audio.time)) }
    }
    private func timestamp(_ seconds: Double) -> String {
        let t = Int(seconds)
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
