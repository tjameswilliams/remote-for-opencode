import AVKit
import Combine
import RemoteKit
import SwiftUI

/// Audio and video the Mac sent whole. AVPlayer plays files, not bytes, so
/// the clip is written to a temporary file under its own name (the
/// extension is how AVFoundation picks a decoder) and removed when the
/// viewer closes.
struct MediaFileView: View {
    let data: Data
    let path: String
    let video: Bool

    @StateObject private var clip = MediaClip()

    private var name: String { (path as NSString).lastPathComponent }

    var body: some View {
        Group {
            if clip.failed {
                Text(video ? "This video couldn't be played." : "This audio couldn't be played.")
                    .font(.footnote)
                    .foregroundStyle(Color.inkMuted)
            } else if let player = clip.player {
                if video {
                    VideoPlayer(player: player)
                } else {
                    AudioPlayerView(clip: clip, name: name, size: data.count)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Keyed on the bytes: a refresh that read back the same file
        // leaves a playing clip alone.
        .task(id: data) { await clip.load(data, name: name) }
        .onDisappear { clip.clear() }
    }
}

/// One clip's player and the temporary file it plays from.
@MainActor
final class MediaClip: ObservableObject {
    @Published private(set) var player: AVPlayer?
    @Published private(set) var failed = false
    @Published private(set) var playing = false
    @Published private(set) var duration: Double = 0
    /// Seconds in. The slider writes it while dragging; the player only
    /// writes it when nobody is.
    @Published var position: Double = 0
    var scrubbing = false

    private var folder: URL?
    private var timeObserver: Any?
    private var subscriptions: Set<AnyCancellable> = []

    private static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("FilePreviews", isDirectory: true)
    /// Whatever a crash left behind goes the first time a clip opens.
    private static var swept = false

    func load(_ data: Data, name: String) async {
        clear()
        if !Self.swept {
            Self.swept = true
            try? FileManager.default.removeItem(at: Self.root)
        }
        let folder = Self.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent(name)
        self.folder = folder
        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: url)
            }.value
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: folder)
                return
            }
            let asset = AVURLAsset(url: url)
            let (playable, length) = try await asset.load(.isPlayable, .duration)
            guard !Task.isCancelled else { return }
            guard playable else { failed = true; return }
            duration = length.seconds.isFinite ? length.seconds : 0
            attach(AVPlayer(playerItem: AVPlayerItem(asset: asset)))
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    func clear() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        subscriptions.removeAll()
        let hadPlayer = player != nil
        player?.pause()
        player = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        failed = false
        playing = false
        position = 0
        duration = 0
        #if os(iOS)
        // Hands the speaker back, so music the clip paused resumes.
        let session = AVAudioSession.sharedInstance()
        if hadPlayer, session.category == .playback {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    func toggle() {
        guard let player else { return }
        if playing { player.pause() } else { player.play() }
    }

    func seek(to seconds: Double) {
        player?.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero
        )
    }

    private func attach(_ player: AVPlayer) {
        #if os(iOS)
        // Dictation leaves the session recording-only, and the default
        // category goes quiet under the silent switch; a clip the user
        // tapped play on should be heard either way.
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        #endif
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.scrubbing, time.seconds.isFinite else { return }
                self.position = time.seconds
            }
        }
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in self?.playing = status != .paused }
            .store(in: &subscriptions)
        NotificationCenter.default
            .publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // Back to the start, ready to play again.
                self?.player?.seek(to: .zero)
                self?.position = 0
            }
            .store(in: &subscriptions)
        self.player = player
    }
}

/// Audio has nothing to look at, so: what it is, play, and a scrubber.
private struct AudioPlayerView: View {
    @ObservedObject var clip: MediaClip
    let name: String
    let size: Int

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 36))
                .foregroundStyle(Color.inkFaint)
            Text(name)
                .font(.headline)
                .foregroundStyle(Color.ink)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text(FileBrowser.size(size))
                .font(.caption)
                .foregroundStyle(Color.inkFaint)
            HStack(spacing: 12) {
                Button(action: clip.toggle) {
                    Image(systemName: clip.playing ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.ink)
                .accessibilityLabel(clip.playing ? "Pause" : "Play")

                Slider(value: $clip.position, in: 0 ... max(clip.duration, 0.01)) { editing in
                    clip.scrubbing = editing
                    if !editing { clip.seek(to: clip.position) }
                }
                .disabled(clip.duration == 0)
                .accessibilityLabel("Position")

                Text("\(Self.time(clip.position)) / \(Self.time(clip.duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.inkMuted)
                    .fixedSize()
            }
            .frame(maxWidth: 440)
            .padding(.top, 8)
        }
        .padding(24)
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}
