import AVFoundation
import AVKit
import AppKit
import ZirconiaCore

private func clockText(_ value: Double) -> String {
    guard value.isFinite && value >= 0 && value < 1e9 else { return "–:––" }
    let n = Int(value)
    return n >= 3600
        ? String(format: "%d:%02d:%02d", n / 3600, (n / 60) % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
}

final class PlaybackView: Panel {
    let player: AVPlayer
    let start: Double
    let stop: Double?
    private let audio: Bool
    private let compact: Bool
    private let name: NSTextField
    private let timing = label("", 11, .medium, .mutedInk)
    private let thumb = iconView("waveform", .zircon, 27)
    private let well = Panel(fill: NSColor.quaternaryLabelColor, radius: 12)
    private let play = ActionButton("play.fill", tip: "Play or pause", size: 16, color: .zircon)
    private let link = ActionButton("link", tip: "Copy a link to this timestamp", size: 13, color: .mutedInk)
    private let track = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private lazy var surface = Glass(radius: 20, interactive: true)
    private var movie: AVPlayerView?
    private var observer: Any?
    private var state: NSKeyValueObservation?
    private var videoSize: NSKeyValueObservation?
    var onSize: ((NSSize) -> Void)?
    private var ended: NSObjectProtocol?
    private var duration: Double?
    var copyTime: ((Double) -> Void)?
    var failed: (() -> Void)?

    init(url: URL, target: MediaTarget, compact: Bool) {
        self.compact = compact
        audio = FileKind(url.path) == .audio
        name = label(url.deletingPathExtension().lastPathComponent, 13.5, .semibold, .ink)
        start = target.start ?? 0
        stop = target.stop
        let item = AVPlayerItem(url: url)
        player = AVPlayer(playerItem: item)
        super.init(frame: .zero)
        player.actionAtItemEnd = .pause
        item.reversePlaybackEndTime = timestamp(start)
        if let stop { item.forwardPlaybackEndTime = timestamp(stop) }
        if start > 0 { seek(start) }
        if audio {
            track.target = self
            track.action = #selector(scrub)
            track.isContinuous = true
            track.trackFillColor = .zircon
            track.setAccessibilityLabel("Playback position")
            play.run = { [weak self] in self?.toggle() }
            surface.content.add(well, thumb, play, name, timing, track, link)
            addSubview(surface)
            timing.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            timing.alignment = .right
        } else {
            let view = AVPlayerView()
            view.videoGravity = .resizeAspect
            videoSize = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
                let size = item.presentationSize
                guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
                DispatchQueue.main.async { self?.onSize?(size) }
            }
            view.player = player
            view.controlsStyle = .floating
            view.showsFullScreenToggleButton = true
            add(view, link)
            link.useBezel()
            link.contentTintColor = .labelColor
            movie = view
        }
        link.run = { [weak self] in
            guard let self else { return }
            self.copyTime?(self.position)
        }
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.15, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in self?.update() }
        state = item.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if item.status == .failed { self.failed?() }
                if item.status == .readyToPlay {
                    if item.duration.seconds.isFinite { self.duration = item.duration.seconds }
                    if self.start > 0 { self.seek(self.start) }
                    self.update()
                }
            }
        }
        ended = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item, queue: .main
        ) { [weak self] _ in
            self?.player.pause()
            self?.seek(self?.start ?? 0)
            self?.update()
        }
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { player.pause() }
        super.viewWillMove(toWindow: newWindow)
    }
    deinit {
        state?.invalidate()
        videoSize?.invalidate()
        if let observer { player.removeTimeObserver(observer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
        player.pause()
    }

    private func timestamp(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 600) }
    private var end: Double { min(stop ?? .infinity, duration ?? .infinity) }
    var position: Double {
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? max(start, seconds) : start
    }
    func seek(_ value: Double) {
        let destination = min(end, max(start, value))
        player.seek(to: timestamp(destination), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func toggle() {
        if player.timeControlStatus == .paused {
            if position < start || position >= end - 0.02 { seek(start) }
            player.play()
        } else {
            player.pause()
        }
        update()
    }
    @objc private func scrub() { seek(track.doubleValue) }
    private func update() {
        if player.currentTime().seconds < start - 0.05 && player.rate != 0 { seek(start) }
        guard audio else { return }
        let playing = player.timeControlStatus != .paused
        play.image = symbol(playing ? "pause.fill" : "play.fill", 16)
        track.minValue = start
        track.maxValue = end.isFinite ? max(start + 0.01, end) : max(start + 1, position)
        track.doubleValue = position
        timing.stringValue = "\(clockText(position))  /  \(clockText(end))"
        track.toolTip = timing.stringValue
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        if audio {
            let sw = compact ? w : min(600, max(100, w - 52))
            let sh: CGFloat = min(h, compact ? 84 : 112)
            surface.place((w - sw) / 2, (h - sh) / 2, sw, sh)
            let small = sw < 395
            well.isHidden = small
            thumb.isHidden = small
            let side: CGFloat = small ? 12 : 82
            well.place(14, (sh - 54) / 2, 54, 54)
            thumb.place(20, (sh - 42) / 2, 42, 42)
            play.place(side - 5, sh / 2 - 1, 28, 28)
            let titleEnd = sw - (compact ? 78 : 44)
            timing.isHidden = titleEnd - side < 170
            name.place(side, sh / 2 - 25, titleEnd - side - (timing.isHidden ? 0 : 112), 19)
            timing.place(titleEnd - 106, sh / 2 - 23, 106, 16)
            track.place(side + 28, sh / 2 + 2, sw - side - (compact ? 70 : 42), 22)
            link.place(sw - 40, sh / 2 - 31, 27, 27)
        } else {
            movie?.frame = bounds
            link.place(12, 12, 32, 32)
        }
    }
}
