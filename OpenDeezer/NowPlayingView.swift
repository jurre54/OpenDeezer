import SwiftUI
import AVFoundation
import MediaPlayer
import SliderControl

/// Full-screen Now Playing sheet: big artwork, Liquid-Glass transport,
/// scrubber, shuffle/repeat, like, lyrics and the Connect device picker.
struct NowPlayingView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var downloads: DownloadStore
    @Environment(\.dismissFullScreenSheet) private var dismissFullScreenSheet

    @State private var showLyrics = false
    @State private var showDevices = false
    @State private var showQueue = false
    @State private var isScrubbing = false
    @State private var isVolumeScrubbing = false
    @State private var scrubValue: Double = 0
    @StateObject private var systemVolume = SystemVolumeModel()

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    Spacer()
                    artwork(size: artworkSize(in: geo.size))
                        .padding(.top, 12)
                    Spacer()
                    VStack {
                        titleRow
                            .padding(.top, 28)
                            .padding(.horizontal, 28)
                        if !player.connectedDeviceAddr.isEmpty {
                            castingBanner
                                .padding(.top, 16)
                                .padding(.horizontal, 28)
                        }
                        scrubber
                            .padding(.top, 18)
                            .padding(.horizontal, 28)
                    }
                    Spacer()
                    transport
                        .padding(.top, 22)
                        .padding(.horizontal, 12)
                    Spacer()
                    VStack {
                        volumeRow
                            .padding(.top, 26)
                            .padding(.bottom, 8)
                            .padding(.horizontal, 28)
                        bottomBar
                            .padding(.horizontal, 28)
                            .padding(.bottom, 8)
                    }
                }
                .frame(minHeight: geo.size.height)
            }
            .background(nowPlayingBackground)
            .toolbar {
                if !player.connectedDeviceAddr.isEmpty {
                    ToolbarItem(placement: .principal) {
                        Label("Connect", systemImage: "hifispeaker.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.accent)
                    }
                }
            }
        }
        .sheet(isPresented: $showLyrics) {
            if let track = player.current {
                LyricsView(track: track)
            }
        }
        .sheet(isPresented: $showDevices) {
            DevicePickerView()
        }
        .sheet(isPresented: $showQueue) {
            UpNextView()
        }
        .interactiveDismissDisabled(isScrubbing || isVolumeScrubbing)
        .onChange(of: player.hasNowPlaying) { _, hasNowPlaying in
            if !hasNowPlaying { dismissFullScreenSheet() }
        }
        // Re-sync liked ids from server truth when the player opens so the heart
        // is accurate for the current (and every) track.
        .task { await library.refreshFavoriteIDs() }
    }

    /// Explicit "Playing on <device>" indicator with a Play-here shortcut, shown
    /// while routed to a Connect device (beyond the small toolbar Connect label).
    private var castingBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "hifispeaker.2.fill")
                .font(.title3)
                .foregroundStyle(Palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Playing on")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(player.connectedDeviceLabel)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            Spacer()
            Button {
                Task { await player.disconnect() }
            } label: {
                Text("Play here")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.accent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassCard(cornerRadius: 18)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Playing on \(player.connectedDeviceLabel)"))
    }

    // MARK: - Sections

    @ViewBuilder private func artwork(size: CGFloat) -> some View {
        RemoteArtwork(url: player.current?.artworkUrl ?? "", cornerRadius: 12)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
    }

    private var titleRow: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading) {
                HStack(spacing: 6) {
                    Text(player.current?.name ?? "")
                        .font(.title3.weight(.bold))
                        .tracking(-0.1)
                        .lineLimit(1)
                    if player.current?.explicit == true {
                        ExplicitBadge()
                    }
                    if player.isPreview {
                        PreviewBadge()
                    }
                }
                Text(player.current?.artistLine ?? "")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                if let track = player.current { library.toggleFavorite(track) }
            } label: {
                Image(systemName: (player.current.map { library.isFavorite($0.id) } ?? false) ? "heart.circle.fill" : "heart.circle.fill")
                    .font(.system(size: 25))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundColor(.primary)
                    
                    
            }
            .accessibilityLabel(isFavorite ? String(localized: "Unlike") : String(localized: "Like"))
            trackMenu
        }
    }

    private var scrubber: some View {
        VStack(spacing: 4) {
            SliderControlView(
                value: Binding(
                    get: { isScrubbing ? scrubValue : Double(player.positionMs) },
                    set: { scrubValue = $0 }
                ),
                in: 0...max(Double(player.durationMs), 1),
                onEditingChanged: { editing in
                    if editing {
                        isScrubbing = true
                        scrubValue = Double(player.positionMs)
                    } else {
                        player.seek(to: Int64(scrubValue))
                        isScrubbing = false
                    }
                }
            )
            .progressColor(.primary.opacity(0.6), enlarged: .primary)
            .trackColor(.primary.opacity(0.3))
            .accessibilityLabel("Playback position")

            HStack {
                Text(Track.timeText(isScrubbing ? Int64(scrubValue) : player.positionMs))
                    .bold()
                    .opacity(isScrubbing ? 1.0 : 0.3)
                Spacer()
                Text("-" + Track.timeText(player.durationMs - player.positionMs))
                    .bold()
                    .opacity(0.3)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.primary)
            .bold()
        }
    }

    private var transport: some View {
        HStack(alignment: .center, spacing: 7) {
            Spacer()
            // Button { player.toggleShuffle() } label: {
            //     Image(systemName: "shuffle")
            //         .font(.system(size: 18))
            //         .foregroundStyle(player.isShuffle ? Palette.accent : .secondary)
            //         .frame(maxWidth: .infinity, minHeight: 44)
            // }
            // .disabled(player.queue.count < 2)
            // .accessibilityLabel("Shuffle")
            // .accessibilityAddTraits(player.isShuffle ? .isSelected : [])
            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30))
            }
            .accessibilityLabel("Previous")
            Spacer()
            Button { player.togglePlayPause() } label: {
                Group {
                    if player.isPlaying {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 44))
                            .frame(width: 44, height: 44)
                            .transition(iconTransition)
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 44))
                            .frame(width: 44, height: 44)
                            .transition(iconTransition)
                    }
                }
            }
            .disabled(player.state == .loading)
            .animation(.spring(response: 0.4, dampingFraction: 0.72), value: player.state)
            .accessibilityLabel(playPauseAccessibilityLabel)
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30))
            }
            .disabled(!player.canGoNext)
            .accessibilityLabel("Next")
            // Button { player.cycleRepeat() } label: {
            //     Image(systemName: player.repeatMode.systemImage)
            //         .font(.system(size: 18))
            //         .foregroundStyle(player.repeatMode == .off ? .secondary : Palette.accent)
            //         .frame(maxWidth: .infinity, minHeight: 44)
            // }
            // .disabled(player.queue.isEmpty)
            // .accessibilityLabel("Repeat")
            // .accessibilityValue(player.repeatMode.accessibilityValue)
            // .accessibilityAddTraits(player.repeatMode == .off ? [] : .isSelected)
            Spacer()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }
    private var iconTransition: AnyTransition {
        .scale(scale: 0.01, anchor: .center).combined(with: .opacity)
    }

    private var volumeRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            ZStack {
                // MPVolumeView is the supported system-volume bridge. SliderControl
                // owns the gestures and forwards each value change to its volume slider.
                SystemVolumeControl(model: systemVolume)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                SliderControlView(value: Binding(
                    get: { systemVolume.value },
                    set: { systemVolume.setOutputVolume($0) }
                ), in: 0...1, onEditingChanged: { isVolumeScrubbing = $0 })
                .progressColor(.primary.opacity(0.6), enlarged: .primary)
                .trackColor(.primary.opacity(0.3))
                .accessibilityLabel("Device volume")
            }
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var bottomBar: some View {
        HStack {
            Button { showLyrics = true } label: {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 18))
                    .frame(width: 44, height: 44)
                    .foregroundColor(.primary)
            }
            .accessibilityLabel("Lyrics")
            Spacer()
            Button { showDevices = true } label: {
                Image(systemName: player.connectedDeviceAddr.isEmpty ? "airplay.audio" : "headphones")
                    .font(.system(size: 18))
                    .foregroundColor(.primary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Devices")
            Spacer()
            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 18))
                    .frame(width: 44, height: 44)
                    .foregroundColor(.primary)
            }
            .accessibilityLabel("Up Next")
        }
        .padding(.horizontal, 4)
    }

    /// Overflow menu for the current track: offline caching + full download,
    /// premium-gated like the list rows (Free streams but can't download).
    @ViewBuilder private var trackMenu: some View {
        Menu {
            if session.account?.premium == true, let track = player.current {
                if downloads.isOffline(track.id) {
                    Label("Available Offline", systemImage: "checkmark.circle.fill")
                } else {
                    Button {
                        downloads.downloadForOffline(track, isPremium: true)
                    } label: {
                        Label("Download for Offline", systemImage: "arrow.down.circle")
                    }
                }
                Button {
                    downloads.download(track, isPremium: true)
                } label: {
                    Label("Download", systemImage: "square.and.arrow.down")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(size: 25))
                .symbolRenderingMode(.hierarchical)
                .foregroundColor(.primary)
        }
        .accessibilityLabel("More")
        .disabled(player.current == nil || session.account?.premium != true)
    }

    @ViewBuilder private var nowPlayingBackground: some View {
        if let artwork = player.artwork {
            Image(uiImage: artwork)
                .resizable()
                .scaledToFill()
                .blur(radius: 100)
                .overlay(.ultraThinMaterial)
                .ignoresSafeArea()
        } else {
            Color(.systemBackground).ignoresSafeArea()
        }
    }

    private var isFavorite: Bool {
        player.current.map { library.isFavorite($0.id) } ?? false
    }

    private var playPauseAccessibilityLabel: String {
        if player.state == .loading { return String(localized: "Loading") }
        return player.isPlaying ? String(localized: "Pause") : String(localized: "Play")
    }

    private func artworkSize(in size: CGSize) -> CGFloat {
        let width = max(size.width - 64, 160)
        let height = min(max(size.height * 0.42, 180), 360)
        return min(width, height)
    }
}

/// Small red "E" badge for explicit tracks, reused across list rows.
struct ExplicitBadge: View {
    var body: some View {
        Text("E")
            .font(.caption2.bold())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary, lineWidth: 1))
            .accessibilityLabel("Explicit")
    }
}

/// Accent "Preview" pill shown when the engine served Deezer's 30-second
/// preview for the current track (the rare Free-account fallback).
struct PreviewBadge: View {
    var body: some View {
        Text("Preview")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Palette.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Palette.accent.opacity(0.15), in: Capsule())
    }
}

/// Mirrors hardware volume button and route changes into the custom slider.
@MainActor
private final class SystemVolumeModel: ObservableObject {
    @Published private(set) var value: Double
    private var observation: NSKeyValueObservation?
    private weak var volumeView: MPVolumeView?

    init() {
        let session = AVAudioSession.sharedInstance()
        value = Double(session.outputVolume)
        observation = session.observe(\.outputVolume, options: [.initial, .new]) { [weak self] session, _ in
            let newValue = Double(session.outputVolume)
            Task { @MainActor [weak self] in self?.value = newValue }
        }
    }

    func attach(_ view: MPVolumeView) {
        volumeView = view
    }

    func setOutputVolume(_ requestedValue: Double) {
        let clampedValue = min(1, max(0, requestedValue))
        value = clampedValue
        guard let volumeView else { return }
        volumeView.layoutIfNeeded()
        guard let slider = findSlider(in: volumeView) else { return }
        slider.setValue(Float(clampedValue), animated: false)
        slider.sendActions(for: .valueChanged)
    }

    private func findSlider(in view: UIView) -> UISlider? {
        for child in view.subviews {
            if let slider = child as? UISlider { return slider }
            if let slider = findSlider(in: child) { return slider }
        }
        return nil
    }
}

/// Apple's system volume view provides the system output-volume slider; its
/// interaction is driven by SliderControl so the app retains its own slider behavior.
@MainActor
private struct SystemVolumeControl: UIViewRepresentable {
    let model: SystemVolumeModel

    func makeUIView(context: Context) -> MPVolumeView {
        let volumeView = MPVolumeView()
        volumeView.showsRouteButton = false
        volumeView.showsVolumeSlider = true
        volumeView.backgroundColor = .clear
        volumeView.alpha = 0.02
        model.attach(volumeView)
        return volumeView
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        uiView.showsRouteButton = false
        uiView.showsVolumeSlider = true
        model.attach(uiView)
    }
}