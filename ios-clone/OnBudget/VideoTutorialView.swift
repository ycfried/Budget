// STAGE — VideoTutorialView.swift
//
// The narrated video walkthrough (owner Nov 28, 2026 — the v4
// video replaces the interactive tour's auto-show for new
// sign-ups): a full-screen popup playing the bundled
// StageWalkthrough.mp4 (the owner-approved v4 narrated tour,
// ~3.5 min). It shows once, on first Home entry after a
// household is created or joined in the app
// (AppState.videoTutorialPending), and on demand from
// Settings → App → Replay Tutorial. Skip dismisses at any
// time; when playback ends the button becomes Done. Either
// dismissal marks the video seen (per device), so it never
// shows again. Standard player controls (play/pause/seek)
// come from VideoPlayer. No new onboarding flows — this is
// the one popup, and nothing else changes.
import SwiftUI
import AVKit

struct VideoTutorialView: View {
    @ObservedObject var appState: AppViewModel
    @State private var player: AVPlayer?
    @State private var finished = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                // Pinned close (owner, Nov 30, 2026 — Abi reported
                // some screens hide the back button): this
                // full-screen cover had NO back control at all —
                // only Skip/Done below the video and swipe-right.
                // A top-left X dismisses at any time, like the
                // other full-screen covers.
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close tutorial")
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.top, 8)
                if let player {
                    VideoPlayer(player: player)
                        .aspectRatio(contentMode: .fit)
                } else {
                    // The bundled file is always present; this is
                    // only a guard against a packaging slip.
                    Text("The tutorial video is missing from this build.")
                        .font(.system(size: 15))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // The one action, below the video (the app's rule:
                // action buttons sit below the thing they act on):
                // Skip while playing, Done once it ends. Both
                // dismiss and mark the video seen.
                Button(finished ? "Done" : "Skip") { dismiss() }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier(finished ? "videoTutorial.done" : "videoTutorial.skip")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
            }
        }
        // Build 124 (owner, Nov 29, 2026): swipe-right dismisses
        // the video too — a full-screen cover has no dismiss
        // gesture, and Skip/Done was the only way out. The swipe
        // calls dismiss() (marks the video seen) instead of a raw
        // dismiss, so it never shows again.
        .sheetSwipeBack(onBack: { dismiss() })
        .onAppear {
            // Audit (home, Dec 1, 2026): returning from the
            // background (or from a cover over the video) used to
            // leave the video paused — `onDisappear` pauses it,
            // but this guard returned early whenever a player
            // already existed, so nothing ever resumed it. The
            // player controls let the user press play by hand, but
            // a tutorial that silently stops mid-sentence reads as
            // broken. Resume on every appear until it has played
            // through; a finished video stays on its last frame
            // with Done showing.
            if let player {
                if !finished { player.play() }
                return
            }
            guard let url = Bundle.main.url(forResource: "StageWalkthrough", withExtension: "mp4") else { return }
            let newPlayer = AVPlayer(url: url)
            player = newPlayer
            newPlayer.play()
        }
        .onDisappear {
            player?.pause()
        }
        // Playback finished: swap Skip for Done. Identity check
        // so another player's end event (there is only one, but
        // be exact) cannot flip the button.
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
            finished = true
        }
    }

    private func dismiss() {
        appState.markVideoTutorialSeen()
        appState.showVideoTutorial = false
    }
}
