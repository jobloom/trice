import AVFoundation
import AVKit
import SwiftUI
import TriceCore

@MainActor
final class Playback: ObservableObject {
    let player: AVPlayer
    @Published var problem: String?
    @Published var speed: Float = 1
    private var observer: Any?
    private var status: NSKeyValueObservation?
    private var ready = false
    private var preparing = false
    private let save: (Double) async -> Void

    init(video: Video, url: URL, save: @escaping (Double) async -> Void) {
        self.save = save
        player = AVPlayer(url: url)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { problem = "Audio playback could not start. \(error.localizedDescription)" }
        status = player.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .failed {
                    self.problem = "This video could not be played. It may use an unsupported codec or be damaged."
                } else if item.status == .readyToPlay && !self.preparing {
                    self.preparing = true
                    await self.player.seek(to: CMTime(seconds: video.position, preferredTimescale: 600),
                                           toleranceBefore: .zero, toleranceAfter: .zero)
                    self.ready = true
                }
            }
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.persist() }
        }
    }

    func persist() {
        guard ready else { return }
        let time = player.currentTime().seconds
        guard time.isFinite else { return }
        let save = save
        Task { await save(time) }
    }

    func changeSpeed(_ value: Float) {
        speed = value
        player.defaultRate = value
        if player.rate != 0 { player.playImmediately(atRate: value) }
    }

    func skip(_ seconds: Double) {
        guard ready, let duration = player.currentItem?.duration.seconds, duration.isFinite else { return }
        let target = max(0, min(duration, player.currentTime().seconds + seconds))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() { player.pause(); persist() }

    deinit {
        if let observer { player.removeTimeObserver(observer) }
        status?.invalidate()
    }
}

struct PlayerScreen: View {
    let video: Video
    @StateObject private var playback: Playback
    @Environment(\.scenePhase) private var scenePhase

    init(video: Video, url: URL, save: @escaping (Double) async -> Void) {
        self.video = video
        _playback = StateObject(wrappedValue: Playback(video: video, url: url, save: save))
    }

    var body: some View {
        VStack(spacing: 0) {
            NativePlayer(player: playback.player)
                .background(.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let problem = playback.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout).padding()
            }
            HStack(spacing: 28) {
                Button("Back 10 seconds", systemImage: "gobackward.10") { playback.skip(-10) }
                    .labelStyle(.iconOnly)
                Menu {
                    ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { speed in
                        Button("\(speed.formatted())×") { playback.changeSpeed(speed) }
                    }
                } label: {
                    Text("\(playback.speed.formatted())×").monospacedDigit().frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Playback speed, \(playback.speed.formatted()) times")
                Button("Forward 10 seconds", systemImage: "goforward.10") { playback.skip(10) }
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered).controlSize(.large).padding()
            Text("Playback controls include available audio tracks, subtitles and Picture in Picture.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal).padding(.bottom)
        }
        .navigationTitle(video.title).navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { _, phase in if phase != .active { playback.persist() } }
        .onDisappear { playback.stop() }
    }
}

private struct NativePlayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        controller.player = player
    }
}
