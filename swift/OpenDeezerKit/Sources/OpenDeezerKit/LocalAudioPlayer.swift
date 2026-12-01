import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif

actor LocalAudioPlayer {
    private var status: PlayerStatus = .stopped
    private var duration: Int64 = 0
    private var volume: Double = 1
    private var currentURL: URL?
    #if canImport(AVFoundation)
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let equalizer = AVAudioUnitEQ(numberOfBands: 10)
    private var file: AVAudioFile?
    private var startedAt = Date()
    private var pausedAt: Int64 = 0
    private var completion: (@Sendable () -> Void)?
    private var streamPlayer: AVPlayer?
    private var streamLoader: DeezerStreamLoader?
    private var streamEndObserver: NSObjectProtocol?
    init() {
        engine.attach(node)
        engine.attach(equalizer)
        engine.connect(node, to: equalizer, format: nil)
        engine.connect(equalizer, to: engine.mainMixerNode, format: nil)
    }
    func play(fileURL: URL, durationMilliseconds: Int64, completion: @escaping @Sendable () -> Void) throws {
        stopStreamPlayback()
        do {
            OpenDeezerLog.write("Opening audio file (extension=\(fileURL.pathExtension))")
            #if os(iOS)
            OpenDeezerLog.write("Activating playback audio session")
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            OpenDeezerLog.write("Playback audio session category set")
            try AVAudioSession.sharedInstance().setActive(true)
            OpenDeezerLog.write("Playback audio session activated")
            #endif
            OpenDeezerLog.write("Opening audio file with AVAudioFile")
            let audioFile = try AVAudioFile(forReading: fileURL)
            OpenDeezerLog.write("Audio file opened (sampleRate=\(audioFile.processingFormat.sampleRate), channels=\(audioFile.processingFormat.channelCount), frames=\(audioFile.length))")
            self.file = audioFile
            self.currentURL = fileURL
            self.duration = durationMilliseconds
            self.pausedAt = 0
            self.completion = completion
            node.stop()
            node.volume = Float(volume)
            if !engine.isRunning { try engine.start() }
            node.scheduleFile(audioFile, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { await self?.didFinish() }
            }
            startedAt = Date()
            node.play()
            status = .playing
            OpenDeezerLog.write("AVAudioEngine playback active (engineRunning=\(engine.isRunning), nodePlaying=\(node.isPlaying))")
        } catch {
            OpenDeezerLog.write("Audio player start failed: \(error.localizedDescription)")
            throw OpenDeezerError.playback(error.localizedDescription)
        }
    }
    func play(streamURL: URL, trackID: String, encrypted: Bool, format: AudioFormat,
              storageDirectory: URL, durationMilliseconds: Int64,
              completion: @escaping @Sendable () -> Void) throws {
        stop()
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let loader = try DeezerStreamLoader(sourceURL: streamURL, trackID: trackID, encrypted: encrypted,
                                                format: format, storageDirectory: storageDirectory)
            let asset = AVURLAsset(url: loader.assetURL)
            asset.resourceLoader.setDelegate(loader, queue: loader.queue)
            let item = AVPlayerItem(asset: asset)
            let streamingPlayer = AVPlayer(playerItem: item)
            streamingPlayer.volume = Float(volume)
            self.streamLoader = loader
            self.streamPlayer = streamingPlayer
            self.duration = durationMilliseconds
            self.pausedAt = 0
            self.completion = completion
            self.status = .loading
            streamEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                Task { await self?.didFinish() }
            }
            streamingPlayer.play()
            OpenDeezerLog.write("AVPlayer streaming started (trackID=\(trackID), encrypted=\(encrypted))")
        } catch {
            stopStreamPlayback()
            OpenDeezerLog.write("AVPlayer streaming setup failed (trackID=\(trackID)): \(error.localizedDescription)")
            throw OpenDeezerError.playback(error.localizedDescription)
        }
    }
    func pause() {
        guard status == .playing || status == .loading else { return }
        pausedAt = position()
        streamPlayer?.pause()
        node.pause()
        status = .paused
        OpenDeezerLog.write("Playback paused (positionMs=\(pausedAt))")
    }
    func resume() throws {
        guard status == .paused else { return }
        if let streamPlayer { streamPlayer.play() }
        else { if !engine.isRunning { try engine.start() }; startedAt = Date(); node.play() }
        status = .playing
        OpenDeezerLog.write("Playback resumed")
    }
    func stop() {
        stopStreamPlayback()
        node.stop(); status = .stopped; pausedAt = 0; duration = 0; file = nil; currentURL = nil
        OpenDeezerLog.write("Playback stopped")
    }
    func seek(milliseconds: Int64) throws {
        if let streamPlayer {
            let target = max(0, milliseconds)
            pausedAt = target
            streamPlayer.seek(to: CMTime(value: target, timescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        guard let file else { throw OpenDeezerError.playback("There is no active track.") }
        let wasPlaying = status == .playing
        let frame = AVAudioFramePosition(max(0, milliseconds) * Int64(file.processingFormat.sampleRate) / 1000)
        let bounded = min(frame, file.length)
        node.stop()
        file.framePosition = bounded
        pausedAt = milliseconds
        startedAt = Date()
        node.scheduleSegment(file, startingFrame: bounded, frameCount: AVAudioFrameCount(max(0, file.length - bounded)), at: nil) { [weak self] in
            Task { await self?.didFinish() }
        }
        if wasPlaying { node.play(); status = .playing } else { status = .paused }
    }
    func setVolume(_ value: Double) { volume = min(1, max(0, value)); node.volume = Float(volume); streamPlayer?.volume = Float(volume) }
    func setEqualizer(_ settings: EqualizerSettings) {
        equalizer.bypass = !settings.enabled
        equalizer.globalGain = Float(settings.preampDB)
        for (index, band) in equalizer.bands.enumerated() where index < settings.gainsDB.count {
            band.filterType = .parametric
            band.frequency = Float(EqualizerSettings.frequencies[index])
            band.bandwidth = 1
            band.gain = Float(settings.gainsDB[index])
            band.bypass = false
        }
    }
    func position() -> Int64 {
        if let streamPlayer {
            let seconds = streamPlayer.currentTime().seconds
            return seconds.isFinite ? max(0, Int64(seconds * 1_000)) : pausedAt
        }
        guard status == .playing, let render = node.lastRenderTime, let time = node.playerTime(forNodeTime: render) else { return pausedAt }
        let ms = Int64(Double(time.sampleTime) / time.sampleRate * 1000)
        return min(duration > 0 ? duration : ms, max(0, ms))
    }
    func currentStatus() -> PlayerStatus {
        guard let streamPlayer else { return status }
        if streamPlayer.currentItem?.status == .failed { return .failed }
        if status == .paused || status == .finished || status == .stopped { return status }
        return streamPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate ? .loading : .playing
    }
    func currentDuration() -> Int64 { duration }
    func currentVolume() -> Double { volume }
    private func stopStreamPlayback() {
        if let streamEndObserver { NotificationCenter.default.removeObserver(streamEndObserver) }
        streamEndObserver = nil
        streamPlayer?.pause()
        streamPlayer?.replaceCurrentItem(with: nil)
        streamPlayer = nil
        streamLoader?.cancel()
        streamLoader = nil
    }
    private func didFinish() { status = .finished; OpenDeezerLog.write("Audio player reported end of file"); completion?(); completion = nil }
    #else
    init() {}
    func play(fileURL: URL, durationMilliseconds: Int64, completion: @escaping @Sendable () -> Void) throws {
        throw OpenDeezerError.unavailable("AVFoundation playback is only available on Apple platforms.")
    }
    func pause() {}
    func resume() throws { throw OpenDeezerError.unavailable("AVFoundation playback is only available on Apple platforms.") }
    func stop() { status = .stopped }
    func seek(milliseconds: Int64) throws { throw OpenDeezerError.unavailable("AVFoundation playback is only available on Apple platforms.") }
    func setVolume(_ value: Double) { volume = min(1, max(0, value)) }
    func setEqualizer(_ settings: EqualizerSettings) {}
    func position() -> Int64 { 0 }
    func currentStatus() -> PlayerStatus { status }
    func currentDuration() -> Int64 { duration }
    func currentVolume() -> Double { volume }
    #endif
}
