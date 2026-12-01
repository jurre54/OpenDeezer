import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct OpenDeezerConfiguration: Sendable {
    public let storageDirectory: URL
    public let requestTimeout: TimeInterval
    public let automaticallyAdvancesQueue: Bool
    public init(storageDirectory: URL? = nil, requestTimeout: TimeInterval = 30,
                automaticallyAdvancesQueue: Bool = true) {
        self.storageDirectory = storageDirectory ?? Self.defaultStorageDirectory()
        self.requestTimeout = requestTimeout
        self.automaticallyAdvancesQueue = automaticallyAdvancesQueue
    }
    private static func defaultStorageDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("OpenDeezerKit", isDirectory: true)
    }
}

public actor OpenDeezerClient {
    private let service: DeezerService
    private let store: LocalStore
    private let player: LocalAudioPlayer
    private var configuration: OpenDeezerConfiguration
    private var settings = ClientSettings()
    private var loadedSettings = false
    private var currentTrack: Track?
    private var currentIsPreview = false
    private var currentFormat: AudioFormat?
    private var currentListeningStartedAt: Date?
    private var currentMediaKind = "track"
    private var queue: [Track] = []
    private var queueIndex: Int?
    private var repeatMode: RepeatMode = .off
    private var shuffled = false
    private var finishedCount = 0
    private var continuations: [UUID: AsyncStream<PlaybackSnapshot>.Continuation] = [:]
    private var updateTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var sleepDeadline: Date?
    private var sleepAtTrackEnd = false

    public init(configuration: OpenDeezerConfiguration = .init(), session: URLSession? = nil) throws {
        self.configuration = configuration
        let networkingSession: URLSession
        if let session {
            networkingSession = session
        } else {
            let sessionConfiguration = URLSessionConfiguration.default
            sessionConfiguration.timeoutIntervalForRequest = configuration.requestTimeout
            sessionConfiguration.timeoutIntervalForResource = max(configuration.requestTimeout, 60)
            networkingSession = URLSession(configuration: sessionConfiguration)
        }
        service = DeezerService(session: networkingSession)
        store = try LocalStore(root: configuration.storageDirectory)
        player = LocalAudioPlayer()
    }

    public func login(credential: String) async throws -> Account {
        let account = try await service.login(arl: credential)
        await publish()
        return account
    }
    public func logout() async {
        await recordCurrentListening()
        updateTask?.cancel(); sleepTask?.cancel()
        await player.stop(); await service.logout()
        currentTrack = nil; currentFormat = nil; currentIsPreview = false
        queue = []; queueIndex = nil; finishedCount = 0
        await publish()
    }
    public func account() async throws -> Account {
        guard let account = await service.account else { throw OpenDeezerError.authenticationRequired }
        return account
    }

    public func search(_ query: String) async throws -> SearchResults { try await service.search(query) }
    public func home() async throws -> Home { try await service.home() }
    public func favorites() async throws -> [Track] { try await service.favorites() }
    public func favoriteIDs() async throws -> Set<String> { try await service.favoriteIDs() }
    public func playlists() async throws -> [Playlist] { try await service.playlists() }
    public func playlistTracks(_ playlistID: String) async throws -> [Track] { try await service.playlistTracks(playlistID) }
    public func albumTracks(_ albumID: String) async throws -> [Track] { try await service.albumTracks(albumID) }
    public func flow() async throws -> [Track] { try await service.flow() }
    public func trackMix(seedTrackID: String) async throws -> [Track] { try await service.trackMix(seedTrackID) }
    public func artistMix(seedArtistID: String) async throws -> [Track] { try await service.artistMix(seedArtistID) }
    public func artistTop(_ artistID: String) async throws -> [Track] { try await service.artistTop(artistID) }
    public func artistProfile(_ artistID: String) async throws -> ArtistProfile { try await service.artistProfile(artistID) }
    public func charts() async throws -> Charts { try await service.charts() }
    public func lyrics(trackID: String) async throws -> Lyrics { try await service.lyrics(trackID) }
    public func searchPodcasts(_ query: String) async throws -> [Podcast] { try await service.searchPodcasts(query) }
    public func podcastEpisodes(podcastID: String) async throws -> [Episode] { try await service.podcastEpisodes(podcastID) }

    public func addFavorite(trackID: String) async throws { try await service.addFavorite(trackID) }
    public func removeFavorite(trackID: String) async throws { try await service.removeFavorite(trackID) }
    public func addToPlaylist(playlistID: String, trackID: String) async throws { try await service.addToPlaylist(playlistID, track: trackID) }
    public func removeFromPlaylist(playlistID: String, trackID: String) async throws { try await service.removeFromPlaylist(playlistID, track: trackID) }
    public func createPlaylist(title: String) async throws -> String { try await service.createPlaylist(title) }
    public func renamePlaylist(id: String, title: String) async throws { try await service.renamePlaylist(id, title: title) }
    public func deletePlaylist(id: String) async throws { try await service.deletePlaylist(id) }

    public func playbackUpdates() -> AsyncStream<PlaybackSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuations[id] = continuation
            continuation.yield(makeSnapshot(position: 0, status: .stopped, duration: 0, volume: 1))
            continuation.onTermination = { [weak self] _ in Task { await self?.removeContinuation(id) } }
        }
    }
    public func playbackSnapshot() async -> PlaybackSnapshot {
        makeSnapshot(position: await player.position(), status: await player.currentStatus(),
                     duration: await player.currentDuration(), volume: await player.currentVolume())
    }
    public func nowPlaying() -> Track? { currentTrack }
    public func playbackFinishedCount() -> Int { finishedCount }

    public func setQueue(_ tracks: [Track], startingAt index: Int = 0) async {
        queue = tracks
        queueIndex = tracks.isEmpty ? nil : min(max(index, 0), tracks.count - 1)
        if let queueIndex { currentTrack = tracks[queueIndex] }
        await publish()
    }
    public func setQueueIndex(_ index: Int) async throws {
        guard queue.indices.contains(index) else { throw OpenDeezerError.unavailable("Queue index is out of range.") }
        queueIndex = index; try await play(queue[index])
    }
    /// Updates the selected queue row without starting playback.
    public func selectQueueIndex(_ index: Int) async throws {
        guard queue.indices.contains(index) else { throw OpenDeezerError.unavailable("Queue index is out of range.") }
        queueIndex = index
        currentTrack = queue[index]
        await publish()
    }
    public func insertNext(_ track: Track) async {
        let insertAt = min((queueIndex ?? -1) + 1, queue.count)
        queue.insert(track, at: insertAt); await publish()
    }
    public func removeFromQueue(at index: Int) async throws {
        guard queue.indices.contains(index) else { throw OpenDeezerError.unavailable("Queue index is out of range.") }
        queue.remove(at: index)
        if queue.isEmpty { queueIndex = nil; currentTrack = nil }
        else if let old = queueIndex {
            if index < old { queueIndex = old - 1 }
            else if index == old { queueIndex = min(old, queue.count - 1); currentTrack = queue[queueIndex!] }
        }
        await publish()
    }
    public func moveQueueItem(from source: Int, to destination: Int) async throws {
        guard queue.indices.contains(source), (0...queue.count).contains(destination) else {
            throw OpenDeezerError.unavailable("Queue position is out of range.")
        }
        let item = queue.remove(at: source)
        let target = min(destination, queue.count)
        queue.insert(item, at: target)
        if let index = queueIndex {
            if source == index { queueIndex = target }
            else if source < index && target >= index { queueIndex = index - 1 }
            else if source > index && target <= index { queueIndex = index + 1 }
        }
        await publish()
    }
    public func setRepeatMode(_ mode: RepeatMode) async { repeatMode = mode; await publish() }
    public func setShuffleEnabled(_ enabled: Bool) async { shuffled = enabled; await publish() }

    public func play(_ track: Track) async throws {
        OpenDeezerLog.write("Play requested (trackID=\(track.id), title=\(track.name))")
        await recordCurrentListening()
        await loadSettingsIfNeeded()
        currentTrack = track
        currentMediaKind = "track"
        await publish(status: .loading)
        do {
            if let cacheURL = offlineFileURL(for: track.id) {
                OpenDeezerLog.write("Using offline cached track (trackID=\(track.id))")
                try await startPlayer(fileURL: cacheURL, duration: track.durationMilliseconds)
            } else {
                let source = try await service.resolveTrack(track.id, quality: settings.quality)
                currentFormat = source.format
                currentIsPreview = source.isPreview
                if settings.equalizer.enabled {
                    // AVPlayer's streaming path cannot run through the app's AVAudioEngine EQ graph.
                    // Keep the existing decoded-file path when EQ is enabled.
                    var bytes = try await service.download(source)
                    if source.encrypted {
                        var cipher = DeezerStripeDecryptor(trackID: track.id)
                        bytes = cipher.feed(bytes, finish: true)
                    }
                    let fileURL = try writeMedia(bytes, id: track.id, format: source.format, temporary: true)
                    try await startPlayer(fileURL: fileURL, duration: track.durationMilliseconds)
                } else {
                    try await startStreamingPlayer(source: source, trackID: track.id, duration: track.durationMilliseconds)
                }
            }
            OpenDeezerLog.write("Playback started (trackID=\(track.id))")
        } catch {
            OpenDeezerLog.write("Play failed (trackID=\(track.id)): \(error.localizedDescription)")
            await publish(status: .failed)
            throw error
        }
    }
    public func play(trackID: String, durationMilliseconds: Int64 = 0) async throws {
        let track = queue.first(where: { $0.id == trackID }) ?? Track(id: trackID, name: "", durationMilliseconds: durationMilliseconds)
        try await play(track)
    }
    public func play(_ episode: Episode) async throws {
        OpenDeezerLog.write("Episode play requested (episodeID=\(episode.id), title=\(episode.title))")
        await recordCurrentListening()
        currentTrack = Track(id: episode.id, name: episode.title, durationMilliseconds: episode.durationMilliseconds,
                             artists: [Artist(id: "", name: episode.podcastName)], albumName: episode.podcastName, artworkURL: episode.artworkURL)
        currentIsPreview = false; currentFormat = .mp3_128
        currentMediaKind = "episode"
        await publish(status: .loading)
        do {
            let source = try await service.resolveEpisode(episode.id)
            try await startStreamingPlayer(source: source, trackID: episode.id, duration: episode.durationMilliseconds)
            OpenDeezerLog.write("Episode playback started (episodeID=\(episode.id))")
        } catch {
            OpenDeezerLog.write("Episode play failed (episodeID=\(episode.id)): \(error.localizedDescription)")
            await publish(status: .failed)
            throw error
        }
    }
    public func pause() async { await player.pause(); await publish() }
    public func resume() async throws { try await player.resume(); await publish() }
    public func togglePlayback() async throws {
        if await player.currentStatus() == .playing { await pause() } else { try await resume() }
    }
    public func stop() async { await recordCurrentListening(); await player.stop(); await publish() }
    public func seek(toMilliseconds value: Int64) async throws { try await player.seek(milliseconds: value); await publish() }
    public func setVolume(_ value: Double) async { await player.setVolume(value); await publish() }
    public func setAudioQuality(_ value: AudioQuality) async throws { await loadSettingsIfNeeded(); settings.quality = value; try await saveSettings() }
    public func setReplayGainEnabled(_ value: Bool) async throws { await loadSettingsIfNeeded(); settings.replayGainEnabled = value; try await saveSettings() }
    public func setGaplessEnabled(_ value: Bool) async throws { await loadSettingsIfNeeded(); settings.gaplessEnabled = value; try await saveSettings() }
    public func setCrossfade(milliseconds: Int) async throws { await loadSettingsIfNeeded(); settings.crossfadeMilliseconds = max(0, milliseconds); try await saveSettings() }
    public func settingsSnapshot() async -> ClientSettings { await loadSettingsIfNeeded(); return settings }
    public func setAdsDisabled(_ value: Bool) async throws { await loadSettingsIfNeeded(); settings.adsDisabled = value; try await saveSettings() }
    public func equalizerState() async -> EqualizerState {
        await loadSettingsIfNeeded()
        return EqualizerState(settings: settings.equalizer)
    }
    public func setEqualizerEnabled(_ enabled: Bool) async throws {
        await loadSettingsIfNeeded(); settings.equalizer.enabled = enabled
        await player.setEqualizer(settings.equalizer); try await saveSettings()
    }
    public func setEqualizerMono(_ mono: Bool) async throws {
        await loadSettingsIfNeeded(); settings.equalizer.mono = mono; try await saveSettings()
    }
    public func setEqualizerPreset(_ name: String) async throws {
        let presets: [String: [Double]] = [
            "flat": [0,0,0,0,0,0,0,0,0,0],
            "bass-boost": [6,5,4,2.5,1,0,0,0,0,0],
            "bass-reducer": [-6,-5,-4,-2.5,-1,0,0,0,0,0],
            "treble-boost": [0,0,0,0,0,1,2.5,4,5,6],
            "vocal": [-2,-1,0,1.5,3,3,2,1,0,-1],
            "rock": [5,4,3,1,-0.5,-1,0.5,2.5,3.5,4.5],
            "pop": [-1,0,1.5,3,4,3,1,0,-1,-1.5],
            "jazz": [3,2,1,2,-1.5,-1.5,0,1,2,3],
            "classical": [4,3,2,1.5,-1,-1,0,1.5,3,4],
            "electronic": [4,3.5,1,0,-2,1,0.5,1,3,4.5]
        ]
        guard let gains = presets[name] else { throw OpenDeezerError.unavailable("Unknown equalizer preset: \(name)") }
        await loadSettingsIfNeeded(); settings.equalizer.preset = name; settings.equalizer.gainsDB = gains
        await player.setEqualizer(settings.equalizer); try await saveSettings()
    }
    public func setEqualizerBand(index: Int, gainDB: Double) async throws {
        await loadSettingsIfNeeded()
        guard settings.equalizer.gainsDB.indices.contains(index), gainDB.isFinite else {
            throw OpenDeezerError.unavailable("Equalizer band or gain is invalid.")
        }
        settings.equalizer.preset = "custom"
        settings.equalizer.gainsDB[index] = min(12, max(-12, gainDB))
        await player.setEqualizer(settings.equalizer); try await saveSettings()
    }
    public func setEqualizerPreamp(_ gainDB: Double) async throws {
        await loadSettingsIfNeeded()
        guard gainDB.isFinite else { throw OpenDeezerError.unavailable("Equalizer preamp is invalid.") }
        settings.equalizer.preampDB = min(12, max(-12, gainDB))
        await player.setEqualizer(settings.equalizer); try await saveSettings()
    }

    public func downloadTrack(_ track: Track, to directory: URL? = nil) async throws -> URL {
        let source = try await service.resolveTrack(track.id, quality: settings.quality)
        var data = try await service.download(source)
        if source.encrypted { var cipher = DeezerStripeDecryptor(trackID: track.id); data = cipher.feed(data, finish: true) }
        let target = directory ?? configuration.storageDirectory.appendingPathComponent("Downloads", isDirectory: true)
        do { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true) }
        catch { throw OpenDeezerError.persistence(error.localizedDescription) }
        let file = target.appendingPathComponent("\(safeFileName(track.name.isEmpty ? track.id : track.name)).\(source.format == .flac ? "flac" : "mp3")")
        do { try data.write(to: file, options: .atomic) } catch { throw OpenDeezerError.persistence(error.localizedDescription) }
        return file
    }
    public func downloadForOffline(_ track: Track) async throws -> URL {
        let source = try await service.resolveTrack(track.id, quality: settings.quality)
        var data = try await service.download(source)
        if source.encrypted { var cipher = DeezerStripeDecryptor(trackID: track.id); data = cipher.feed(data, finish: true) }
        return try writeMedia(data, id: track.id, format: source.format, temporary: false)
    }
    public func downloadAlbum(_ albumID: String) async throws -> DownloadSummary { try await batchDownload(try await albumTracks(albumID)) }
    public func downloadPlaylist(_ playlistID: String) async throws -> DownloadSummary { try await batchDownload(try await playlistTracks(playlistID)) }
    public func isAvailableOffline(trackID: String) -> Bool {
        [.flac, .mp3_320, .mp3_128].contains { FileManager.default.fileExists(atPath: offlineURL(for: trackID, format: $0).path) }
    }
    public func offlineDirectory() -> URL { configuration.storageDirectory.appendingPathComponent("Offline", isDirectory: true) }

    public func recordListening(_ entry: HistoryEntry) async throws { try await store.appendHistory(entry) }
    public func recentHistory(limit: Int = 0) async throws -> [HistoryEntry] { try await store.recentHistory(limit: limit) }
    public func historyStats(sinceDays: Int = 0) async throws -> HistoryStats {
        let entries = try await store.recentHistory(limit: 0)
        let since = sinceDays > 0 ? Date.now.addingTimeInterval(-Double(sinceDays) * 86_400) : .distantPast
        let recent = entries.filter { $0.startedAt >= since && $0.mediaKind != "episode" }
        var tracks: [String: (TrackHistoryStat, Int64)] = [:], artists: [String: (ArtistHistoryStat, Int64)] = [:]
        for item in recent {
            let oldTrack = tracks[item.trackID]?.0
            tracks[item.trackID] = (TrackHistoryStat(trackID: item.trackID, title: item.title, artist: item.artist,
                plays: (oldTrack?.plays ?? 0) + 1, totalSeconds: (oldTrack?.totalSeconds ?? 0) + item.durationPlayedSeconds), 0)
            let oldArtist = artists[item.artist]?.0
            artists[item.artist] = (ArtistHistoryStat(artist: item.artist, plays: (oldArtist?.plays ?? 0) + 1,
                totalSeconds: (oldArtist?.totalSeconds ?? 0) + item.durationPlayedSeconds), 0)
        }
        return HistoryStats(topTracks: tracks.values.map(\.0).sorted { $0.plays > $1.plays },
                            topArtists: artists.values.map(\.0).sorted { $0.plays > $1.plays },
                            totalSeconds: recent.reduce(0) { $0 + $1.durationPlayedSeconds })
    }

    public func setSleepTimer(minutes: Int) {
        sleepTask?.cancel(); sleepAtTrackEnd = false
        guard minutes > 0 else { sleepDeadline = nil; return }
        let delay = UInt64(minutes) * 60 * 1_000_000_000
        sleepDeadline = Date().addingTimeInterval(Double(minutes) * 60)
        sleepTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await self?.pause()
        }
    }
    public func setSleepAtTrackEnd() { sleepTask?.cancel(); sleepAtTrackEnd = true; sleepDeadline = nil }
    public func cancelSleepTimer() { sleepTask?.cancel(); sleepTask = nil; sleepDeadline = nil; sleepAtTrackEnd = false }
    public func sleepTimerRemainingMilliseconds() -> Int64? {
        guard let sleepDeadline else { return nil }; return max(0, Int64(sleepDeadline.timeIntervalSinceNow * 1000))
    }

    public func fetch(_ url: URL) async throws -> Data {
        guard url.scheme == "https" else { throw OpenDeezerError.unavailable("Only HTTPS fetches are allowed.") }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OpenDeezerError.network("The requested resource could not be loaded.")
        }
        return data
    }
    public func checkForUpdates() async -> UpdateInfo? {
        guard let url = URL(string: "https://api.github.com/repos/Cycl0o0/OpenDeezer/releases/latest") else { return nil }
        do {
            var request = URLRequest(url: url); request.setValue("OpenDeezerKit", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await URLSession.shared.data(for: request)
            let result = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let version = result?["tag_name"] as? String ?? ""
            let html = result?["html_url"] as? String
            return UpdateInfo(available: !version.isEmpty, version: version, url: html.flatMap(URL.init(string:)))
        } catch { return nil }
    }

    // Connect and the web remote use LAN sockets and multicast. The package's
    // service boundary is explicit so applications can surface these failures.
    public func discoverDevices() async throws -> [Device] { throw OpenDeezerError.unavailable("Connect discovery is not available in this build.") }
    public func connect(to device: Device) async throws { throw OpenDeezerError.unavailable("Connect playback is not available in this build.") }
    public func disconnect() async {}
    public func webRemoteInfo() async throws -> RemoteInfo { throw OpenDeezerError.unavailable("The web remote service is not available in this build.") }

    private func startPlayer(fileURL: URL, duration: Int64) async throws {
        let fileSize = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        OpenDeezerLog.write("Audio player start requested (extension=\(fileURL.pathExtension), bytes=\(fileSize), durationMs=\(duration))")
        try await player.play(fileURL: fileURL, durationMilliseconds: duration) { [weak self] in
            Task { await self?.didFinishTrack() }
        }
        await didStartPlayer()
    }
    private func startStreamingPlayer(source: MediaSource, trackID: String, duration: Int64) async throws {
        OpenDeezerLog.write("Streaming player start requested (trackID=\(trackID), format=\(source.format), encrypted=\(source.encrypted), durationMs=\(duration))")
        try await player.play(streamURL: source.url, trackID: trackID, encrypted: source.encrypted,
                              format: source.format, storageDirectory: configuration.storageDirectory,
                              durationMilliseconds: duration) { [weak self] in
            Task { await self?.didFinishTrack() }
        }
        await didStartPlayer()
    }
    private func didStartPlayer() async {
        if let index = queue.firstIndex(where: { $0.id == currentTrack?.id }) { queueIndex = index }
        if updateTask == nil || updateTask?.isCancelled == true {
            updateTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { break }
                    await self?.publish()
                }
            }
        }
        currentListeningStartedAt = .now
        OpenDeezerLog.write("Audio player running")
        await publish()
    }
    private func didFinishTrack() async {
        await recordCurrentListening()
        finishedCount += 1
        if sleepAtTrackEnd { sleepAtTrackEnd = false; await player.pause(); await publish(); return }
        if !configuration.automaticallyAdvancesQueue { await publish(status: .finished); return }
        guard !queue.isEmpty else { await publish(); return }
        let next: Int?
        if shuffled, queue.count > 1 {
            let candidate = Int.random(in: 0..<queue.count)
            next = candidate == queueIndex ? (candidate + 1) % queue.count : candidate
        }
        else if let i = queueIndex, i + 1 < queue.count { next = i + 1 }
        else if repeatMode == .all, !queue.isEmpty { next = 0 }
        else if repeatMode == .one, let i = queueIndex { next = i }
        else { next = nil }
        if let next { queueIndex = next; try? await play(queue[next]) } else { await publish(status: .finished) }
    }
    private func publish(status override: PlayerStatus? = nil) async {
        let playerStatus = await player.currentStatus()
        let value = makeSnapshot(position: await player.position(), status: override ?? playerStatus,
                                 duration: await player.currentDuration(), volume: await player.currentVolume())
        for continuation in continuations.values { continuation.yield(value) }
    }
    private func makeSnapshot(position: Int64, status: PlayerStatus, duration: Int64, volume: Double) -> PlaybackSnapshot {
        PlaybackSnapshot(status: status, currentTrack: currentTrack, positionMilliseconds: position,
                         durationMilliseconds: duration, volume: volume, format: currentFormat, isPreview: currentIsPreview,
                         repeatMode: repeatMode, isShuffled: shuffled, queue: queue, queueIndex: queueIndex)
    }
    private func recordCurrentListening() async {
        guard let startedAt = currentListeningStartedAt, let track = currentTrack else { return }
        currentListeningStartedAt = nil
        let status = await player.currentStatus()
        let listenedMilliseconds = status == .finished ? track.durationMilliseconds : await player.position()
        let listenedSeconds = max(0, listenedMilliseconds / 1_000)
        let entry = HistoryEntry(trackID: track.id, title: track.name,
                                 artist: track.artistLine, album: track.albumName,
                                 mediaKind: currentMediaKind,
                                 startedAt: startedAt, durationPlayedSeconds: listenedSeconds)
        try? await store.appendHistory(entry)
    }
    private func removeContinuation(_ id: UUID) { continuations[id] = nil }
    private func loadSettingsIfNeeded() async {
        guard !loadedSettings else { return }
        loadedSettings = true
        settings = (try? await store.load(ClientSettings.self, named: "settings.json")) ?? ClientSettings()
        if settings.equalizer.gainsDB.count != EqualizerSettings.frequencies.count {
            settings.equalizer.gainsDB = Array(repeating: 0, count: EqualizerSettings.frequencies.count)
            settings.equalizer.preset = "flat"
        }
        await player.setEqualizer(settings.equalizer)
    }
    private func saveSettings() async throws { try await store.save(settings, named: "settings.json") }
    private func writeMedia(_ data: Data, id: String, format: AudioFormat, temporary: Bool) throws -> URL {
        let directory = temporary ? configuration.storageDirectory.appendingPathComponent("Temporary", isDirectory: true) : offlineDirectory()
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { throw OpenDeezerError.persistence(error.localizedDescription) }
        let ext = format == .flac ? "flac" : "mp3"
        let url = directory.appendingPathComponent("\(safeFileName(id)).\(ext)")
        do { try data.write(to: url, options: .atomic) } catch { throw OpenDeezerError.persistence(error.localizedDescription) }
        return url
    }
    private func offlineURL(for id: String, format: AudioFormat) -> URL {
        offlineDirectory().appendingPathComponent("\(safeFileName(id)).\(format == .flac ? "flac" : "mp3")")
    }
    private func offlineFileURL(for id: String) -> URL? {
        for format in [AudioFormat.flac, .mp3_320, .mp3_128] {
            let url = offlineURL(for: id, format: format)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }
    private func safeFileName(_ value: String) -> String {
        value.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
    }
    private func batchDownload(_ tracks: [Track]) async throws -> DownloadSummary {
        var saved = 0, failed = 0
        for track in tracks {
            do { _ = try await downloadTrack(track); saved += 1 } catch { failed += 1 }
        }
        let directory = configuration.storageDirectory.appendingPathComponent("Downloads", isDirectory: true)
        return DownloadSummary(saved: saved, failed: failed, directory: directory)
    }
}
