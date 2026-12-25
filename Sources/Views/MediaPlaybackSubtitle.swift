import AVFoundation
import SwiftUI

/// Owns playback observation so time changes do not invalidate the transcript/task page.
struct MediaPlaybackSubtitle: View {
    let player: AVPlayer?
    let paragraphs: [MediaTranscriptionParagraph]
    let mode: MediaSubtitleMode
    var isFullScreen = false

    @State private var cues: [MediaSubtitleCue] = []
    @State private var activeText: String?
    @State private var observer: Any?
    @State private var observedPlayer: AVPlayer?

    var body: some View {
        Group {
            if let activeText {
                MediaSubtitleOverlay(text: activeText, isFullScreen: isFullScreen)
                    .accessibilityLabel("Subtitle \(activeText)")
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            rebuildCues()
            observePlayer()
        }
        .onChange(of: paragraphs) { _, _ in rebuildCues() }
        .onChange(of: mode) { _, _ in rebuildCues() }
        .onChange(of: player) { _, _ in observePlayer() }
        .onDisappear { removeObserver() }
    }

    private func rebuildCues() {
        cues = MediaSubtitleTimeline.cues(from: paragraphs, mode: mode)
        updateText(at: player?.currentTime().seconds ?? 0)
    }

    private func observePlayer() {
        removeObserver()
        guard let player else { return }
        observedPlayer = player
        updateText(at: player.currentTime().seconds)
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main
        ) { time in
            updateText(at: time.seconds)
        }
    }

    private func removeObserver() {
        if let observer { observedPlayer?.removeTimeObserver(observer) }
        observer = nil
        observedPlayer = nil
    }

    private func updateText(at time: TimeInterval) {
        let text = MediaSubtitleTimeline.activeCue(at: time, in: cues)?.text
        if text != activeText { activeText = text }
    }
}
