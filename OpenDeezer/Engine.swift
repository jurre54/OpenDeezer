import Foundation
import OpenDeezerKit

typealias KitTrack = OpenDeezerKit.Track
typealias KitArtist = OpenDeezerKit.Artist
typealias KitAlbum = OpenDeezerKit.Album
typealias KitArtistInfo = OpenDeezerKit.ArtistInfo
typealias KitPlaylist = OpenDeezerKit.Playlist
typealias KitEpisode = OpenDeezerKit.Episode

extension OpenDeezerKit.Track {
    fileprivate init(_ value: Track) {
        self.init(id: value.id, name: value.name, durationMilliseconds: value.durationMs,
                  artists: value.artists.map { KitArtist(id: $0.id, name: $0.name) },
                  albumName: value.albumName, artworkURL: URL(string: value.artworkUrl),
                  isExplicit: value.explicit)
    }
}

extension Artist {
    init(_ value: KitArtist) { id = value.id; name = value.name }
}
extension Track {
    init(_ value: KitTrack) {
        self.init(id: value.id, name: value.name, durationMs: value.durationMilliseconds,
                  artists: value.artists.map(Artist.init), artistLine: value.artistLine,
                  artistId: value.artistID, albumName: value.albumName,
                  artworkUrl: value.artworkURL?.absoluteString ?? "", explicit: value.isExplicit)
    }
}
extension Album {
    init(_ value: KitAlbum) {
        id = value.id; name = value.name; artists = value.artists.map(Artist.init)
        artworkUrl = value.artworkURL?.absoluteString ?? ""
    }
}
extension ArtistInfo {
    init(_ value: KitArtistInfo) {
        id = value.id; name = value.name; artworkUrl = value.artworkURL?.absoluteString ?? ""
        nbFans = value.fanCount
    }
}
extension Playlist {
    init(_ value: KitPlaylist) {
        id = value.id; name = value.name; owner = value.owner; trackCount = value.trackCount
        artworkUrl = value.artworkURL?.absoluteString ?? ""
    }
}

/// SwiftUI compatibility adapter. All engine work is performed by OpenDeezerKit;
/// the app models remain private presentation types during this migration.
enum Engine {
    private static let client = try! OpenDeezerClient(
        configuration: OpenDeezerConfiguration(automaticallyAdvancesQueue: false)
    )
    private static let lock = NSLock()
    private static var snapshot = PlaybackSnapshot()
    private static var loggedInCache = false
    private static var loginFailureKind = 1
    private static var finishedCountCache = 0
    private static var sleepEndsAtTrack = false
    private static var sleepUntil: Date?
    private static var settingsCache = ClientSettings()
    private static var updatesTask: Task<Void, Never>?

    private static func update(_ value: PlaybackSnapshot, finishedCount: Int) {
        lock.lock(); snapshot = value; finishedCountCache = finishedCount; lock.unlock()
    }
    private static func stateSnapshot() -> PlaybackSnapshot { lock.lock(); defer { lock.unlock() }; return snapshot }
    private static func rememberLogin(_ value: Bool, failureKind: Int = 1) {
        lock.lock(); loggedInCache = value; loginFailureKind = value ? 0 : failureKind; lock.unlock()
    }
    private static func isLoggedIn() -> Bool { lock.lock(); defer { lock.unlock() }; return loggedInCache }

    static func initEngine(arl: String) async -> Bool {
        OpenDeezerLog.write("App engine initialization started")
        do {
            _ = try await client.login(credential: arl)
            rememberLogin(true)
            updatesTask?.cancel()
            updatesTask = Task {
                let stream = await client.playbackUpdates()
                for await value in stream {
                    update(value, finishedCount: await client.playbackFinishedCount())
                }
            }
            settingsCache = await client.settingsSnapshot()
            OpenDeezerLog.write("App engine initialization succeeded")
            return true
        } catch {
            OpenDeezerLog.write("App engine initialization failed: \(error.localizedDescription)")
            let kind: Int
            if case OpenDeezerError.network = error { kind = 2 } else { kind = 1 }
            rememberLogin(false, failureKind: kind)
            return false
        }
    }
    static func loggedIn() async -> Bool { isLoggedIn() }
    static func loginErrorKind() -> Int { lock.lock(); defer { lock.unlock() }; return loginFailureKind }
    static func setClientInfo(client: String, device: String) {}
    static func account() async throws -> Account {
        let value = try await client.account()
        return Account(userId: value.userID, name: value.name, offer: value.offer,
                       canHq: value.canStreamHighQuality, canHifi: value.canStreamLossless,
                       premium: value.isPremium, loggedIn: true)
    }
    static func checkUpdate() async -> UpdateInfo? {
        guard let value = await client.checkForUpdates() else { return nil }
        return UpdateInfo(current: "", latest: value.version, hasUpdate: value.available,
                          url: value.url?.absoluteString ?? "", notes: "")
    }
    static func logout() async { updatesTask?.cancel(); await client.logout(); rememberLogin(false); update(.init(), finishedCount: 0) }

    static func home() async throws -> HomeResponse {
        let value = try await client.home()
        return HomeResponse(topTracks: value.topTracks.map(Track.init), topAlbums: value.topAlbums.map(Album.init), playlists: value.playlists.map(Playlist.init))
    }
    static func favorites() async throws -> [Track] { try await client.favorites().map(Track.init) }
    static func favoriteIDs() async -> [String] { (try? await client.favoriteIDs().sorted()) ?? [] }
    static func playlists() async throws -> [Playlist] { try await client.playlists().map(Playlist.init) }
    static func playlistTracks(_ id: String) async throws -> [Track] { try await client.playlistTracks(id).map(Track.init) }
    static func albumTracks(_ id: String) async throws -> [Track] { try await client.albumTracks(id).map(Track.init) }
    static func flow() async throws -> [Track] { try await client.flow().map(Track.init) }
    static func trackMix(_ id: String) async throws -> [Track] { try await client.trackMix(seedTrackID: id).map(Track.init) }
    static func artistMix(_ id: String) async throws -> [Track] { try await client.artistMix(seedArtistID: id).map(Track.init) }
    static func artistTop(_ id: String) async throws -> [Track] { try await client.artistTop(id).map(Track.init) }
    static func artistProfile(_ id: String) async throws -> ArtistProfilePage {
        let value = try await client.artistProfile(id)
        return ArtistProfilePage(artist: ArtistInfo(value.artist), top: value.topTracks.map(Track.init),
                                 albums: value.albums.map(Album.init), related: value.relatedArtists.map(ArtistInfo.init))
    }
    static func charts() async throws -> ChartsResponse {
        let value = try await client.charts()
        return ChartsResponse(tracks: value.tracks.map(Track.init), albums: value.albums.map(Album.init),
                              artists: value.artists.map(ArtistInfo.init), playlists: value.playlists.map(Playlist.init))
    }
    static func search(_ query: String) async throws -> SearchResponse {
        let value = try await client.search(query)
        return SearchResponse(tracks: value.tracks.map(Track.init), albums: value.albums.map(Album.init),
                              playlists: value.playlists.map(Playlist.init), artists: value.artists.map(ArtistInfo.init))
    }
    static func lyrics(_ id: String) async throws -> Lyrics {
        let value = try await client.lyrics(trackID: id)
        return Lyrics(plain: value.plainText, synced: value.synchronizedLines.map { LyricLine(timeMs: $0.timeMilliseconds, text: $0.text) })
    }
    static func searchPodcasts(_ query: String) async throws -> [Podcast] {
        try await client.searchPodcasts(query).map { Podcast(id: $0.id, name: $0.name, description: $0.description, artworkUrl: $0.artworkURL?.absoluteString ?? "", episodeCount: $0.episodeCount) }
    }
    static func podcastEpisodes(_ id: String) async throws -> [Episode] {
        try await client.podcastEpisodes(podcastID: id).map { Episode(id: $0.id, title: $0.title, description: $0.description, artworkUrl: $0.artworkURL?.absoluteString ?? "", durationMs: $0.durationMilliseconds, releaseDate: $0.releaseDate, podcastName: $0.podcastName) }
    }

    static func historyRecent(_ limit: Int) async -> [HistoryEntry] {
        (try? await client.recentHistory(limit: limit).map {
            HistoryEntry(trackId: $0.trackID, title: $0.title, artist: $0.artist, album: $0.album,
                         startedAt: Int64($0.startedAt.timeIntervalSince1970), durationPlayedSec: $0.durationPlayedSeconds, kind: $0.mediaKind)
        }) ?? []
    }
    static func historyStats(sinceDays: Int) async -> HistoryStats {
        guard let value = try? await client.historyStats(sinceDays: sinceDays) else { return HistoryStats(topTracks: [], topArtists: [], totalSeconds: 0) }
        return HistoryStats(topTracks: value.topTracks.map { HistoryTrackStat(trackId: $0.trackID, title: $0.title, artist: $0.artist, plays: $0.plays, totalSec: $0.totalSeconds) },
                            topArtists: value.topArtists.map { HistoryArtistStat(artist: $0.artist, plays: $0.plays, totalSec: $0.totalSeconds) }, totalSeconds: value.totalSeconds)
    }

    private static func refreshPlaybackSnapshot() async {
        // The client publishes updates asynchronously. Read the player's live
        // state before returning from a play request so the UI doesn't have to
        // wait for the next AsyncStream delivery to leave its loading state.
        let value = await client.playbackSnapshot()
        let finished = await client.playbackFinishedCount()
        update(value, finishedCount: finished)
    }

    static func play(id: String, durationMs: Int64) async -> Bool {
        do {
            try await client.play(trackID: id, durationMilliseconds: durationMs)
            await refreshPlaybackSnapshot()
            return true
        } catch {
            OpenDeezerLog.write("App play request returned failure (trackID=\(id)): \(error.localizedDescription)")
            return false
        }
    }
    static func playEpisode(id: String, durationMs: Int64, title: String = "", artworkUrl: String = "", podcastName: String = "") async -> Bool {
        do {
            try await client.play(KitEpisode(id: id, title: title, artworkURL: URL(string: artworkUrl),
                                             durationMilliseconds: durationMs, podcastName: podcastName))
            await refreshPlaybackSnapshot()
            return true
        } catch { OpenDeezerLog.write("App episode play request returned failure (episodeID=\(id)): \(error.localizedDescription)"); return false }
    }
    static func preload(id: String) async -> Bool { false }
    static func clearPreload() async {}
    static func pause() async { await client.pause() }
    static func resume() async { try? await client.resume() }
    static func stopImmediately() async { await client.stop() }
    static func togglePause() async { try? await client.togglePlayback() }
    static func stop() async { await client.stop() }
    static func seek(ms: Int64) async { try? await client.seek(toMilliseconds: ms) }
    static func setVolume(_ value: Double) async { await client.setVolume(value) }
    static func setOutputSuspended(_ on: Bool) {}
    static func flushOutput() async {}
    static func volume() -> Double { stateSnapshot().volume }
    static func state() -> Int {
        switch stateSnapshot().status { case .playing: 2; case .loading: 1; case .paused: 3; case .finished, .stopped, .failed: 0 }
    }
    static func positionMS() -> Int64 { stateSnapshot().positionMilliseconds }
    static func durationMS() -> Int64 { stateSnapshot().durationMilliseconds }
    static func finishedCount() -> Int { lock.lock(); defer { lock.unlock() }; return finishedCountCache }
    static func format() -> String { stateSnapshot().format?.rawValue ?? "" }
    static func nowPlaying() async -> Track? { stateSnapshot().currentTrack.map(Track.init) }

    static func addFavorite(_ id: String) async -> Bool { do { try await client.addFavorite(trackID: id); return true } catch { return false } }
    static func removeFavorite(_ id: String) async -> Bool { do { try await client.removeFavorite(trackID: id); return true } catch { return false } }
    static func addToPlaylist(_ playlistID: String, trackID: String) async -> Bool { do { try await client.addToPlaylist(playlistID: playlistID, trackID: trackID); return true } catch { return false } }
    static func removeFromPlaylist(_ playlistID: String, trackID: String) async -> Bool { do { try await client.removeFromPlaylist(playlistID: playlistID, trackID: trackID); return true } catch { return false } }
    static func createPlaylist(_ title: String) async throws -> String { try await client.createPlaylist(title: title) }
    static func renamePlaylist(_ id: String, title: String) async -> Bool { do { try await client.renamePlaylist(id: id, title: title); return true } catch { return false } }
    static func deletePlaylist(_ id: String) async -> Bool { do { try await client.deletePlaylist(id: id); return true } catch { return false } }

    static func setQuality(_ level: Int) { settingsCache.quality = level >= 2 ? .lossless : level == 1 ? .high : .standard; Task { try? await client.setAudioQuality(settingsCache.quality) } }
    static func quality() -> Int { switch settingsCache.quality { case .standard: 0; case .high: 1; case .lossless: 2 } }
    static func setReplayGain(_ on: Bool) { settingsCache.replayGainEnabled = on; Task { try? await client.setReplayGainEnabled(on) } }
    static func replayGain() -> Bool { settingsCache.replayGainEnabled }
    static func setGapless(_ on: Bool) { settingsCache.gaplessEnabled = on; Task { try? await client.setGaplessEnabled(on) } }
    static func gapless() -> Bool { settingsCache.gaplessEnabled }
    static func setCrossfadeMS(_ ms: Int) { settingsCache.crossfadeMilliseconds = ms; Task { try? await client.setCrossfade(milliseconds: ms) } }
    static func crossfadeMS() -> Int { settingsCache.crossfadeMilliseconds }
    static func mediaCacheMB() async -> Int { settingsCache.mediaCacheMegabytes }
    static func setMediaCacheMB(_ mb: Int) async -> Bool { settingsCache.mediaCacheMegabytes = mb; return true }
    static func eqState() async -> EQState? {
        let value = await client.equalizerState()
        return EQState(enabled: value.enabled, mono: value.mono, preampDb: value.preampDB,
                       gainsDb: value.gainsDB, preset: value.preset, bands: value.bands,
                       presets: value.presets)
    }
    static func setEQEnabled(_ on: Bool) { Task { try? await client.setEqualizerEnabled(on) } }
    static func setEQMono(_ on: Bool) { Task { try? await client.setEqualizerMono(on) } }
    static func setEQPreset(_ name: String) { Task { try? await client.setEqualizerPreset(name) } }
    static func setEQBand(index: Int, gainDb: Double) { Task { try? await client.setEqualizerBand(index: index, gainDB: gainDb) } }
    static func setEQPreamp(_ db: Double) { Task { try? await client.setEqualizerPreamp(db) } }

    static func setSleepTimer(minutes: Int, endOfTrack: Bool) {
        sleepEndsAtTrack = endOfTrack; sleepUntil = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
        if endOfTrack { Task { await client.setSleepAtTrackEnd() } }
        else { Task { await client.setSleepTimer(minutes: minutes) } }
    }
    static func cancelSleepTimer() { sleepEndsAtTrack = false; sleepUntil = nil; Task { await client.cancelSleepTimer() } }
    static func sleepActive() -> Bool { sleepEndsAtTrack || (sleepUntil.map { $0 > Date() } ?? false) }
    static func sleepEndOfTrack() -> Bool { sleepEndsAtTrack }
    static func sleepRemainingMS() -> Int64 { sleepUntil.map { max(0, Int64($0.timeIntervalSinceNow * 1000)) } ?? 0 }

    static func discoverDevices(timeoutMs: Int) async -> [Device] { [] }
    static func connectDevice(_ addr: String) async -> Bool { false }
    static func disconnectDevice() async {}
    static func connectedDevice() -> String { "" }
    static func setRepeat(_ mode: Int) async { await client.setRepeatMode(mode == 1 ? .all : mode == 2 ? .one : .off) }
    static func setShuffle(_ on: Bool) async { await client.setShuffleEnabled(on) }
    static func getRepeat() -> String { stateSnapshot().repeatMode.rawValue }
    static func getShuffle() -> Bool { stateSnapshot().isShuffled }
    static func setQueueJSON(_ json: String) async {
        guard let data = json.data(using: .utf8), let tracks = try? JSONDecoder().decode([Track].self, from: data) else { return }
        await client.setQueue(tracks.map(KitTrack.init))
    }
    static func setQueueIndex(_ index: Int) async { try? await client.selectQueueIndex(index) }
    static func queueRemove(_ index: Int) async { try? await client.removeFromQueue(at: index) }
    static func queueMove(from: Int, to: Int) async { try? await client.moveQueueItem(from: from, to: to) }
    static func queueInsertNext(_ track: Track) async { await client.insertNext(KitTrack(track)) }
    static func queueJSON(_ tracks: [Track]) -> String {
        let rows: [[String: Any]] = tracks.map { track in
            ["id": track.id, "name": track.name, "durationMs": track.durationMs,
             "artistLine": track.artistLine, "artistId": track.artistId ?? "",
             "artists": track.artists.map { ["id": $0.id, "name": $0.name] },
             "albumName": track.albumName, "artworkUrl": track.artworkUrl, "explicit": track.explicit]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    static func webRemoteSetEnabled(_ on: Bool) {}
    static func webRemoteInfo() async -> WebRemoteInfo? { nil }
    static func webRemoteQRPNG() async -> Data? { nil }
    static func connectHostSetEnabled(_ on: Bool) {}
    static func connectHostInfo() async -> ConnectHostInfo? { nil }

    struct DownloadResult: Decodable { let path: String?; let error: String? }
    struct OfflineResult: Decodable {
        let status: String?; let key: String?; let trackID: String?; let error: String?
        var cachedTrackID: String? { trackID ?? key?.split(separator: ".", maxSplits: 1).first.map(String.init) }
    }
    struct BatchDownloadResult: Decodable { let saved: Int; let failed: Int; let dir: String; let error: String }
    static func download(id: String, destDir: String = "") async -> DownloadResult {
        do { let url = try await client.downloadTrack(KitTrack(id: id, name: ""), to: destDir.isEmpty ? nil : URL(fileURLWithPath: destDir)); return DownloadResult(path: url.path, error: nil) }
        catch { return DownloadResult(path: nil, error: error.localizedDescription) }
    }
    static func downloadForOffline(id: String) async -> OfflineResult {
        do { let url = try await client.downloadForOffline(KitTrack(id: id, name: "")); return OfflineResult(status: "cached", key: url.lastPathComponent, trackID: id, error: nil) }
        catch { return OfflineResult(status: nil, key: nil, trackID: nil, error: error.localizedDescription) }
    }
    static func downloadAlbum(id: String) async -> BatchDownloadResult { await batch { try await client.downloadAlbum(id) } }
    static func downloadPlaylist(id: String) async -> BatchDownloadResult { await batch { try await client.downloadPlaylist(id) } }
    private static func batch(_ operation: () async throws -> OpenDeezerKit.DownloadSummary) async -> BatchDownloadResult {
        do { let result = try await operation(); return BatchDownloadResult(saved: result.saved, failed: result.failed, dir: result.directory.path, error: "") }
        catch { return BatchDownloadResult(saved: 0, failed: 0, dir: "", error: error.localizedDescription) }
    }
    static func downloadDir() async -> String { clientStorageDirectory().path }
    static func setDownloadDir(_ path: String) async -> Bool { false }
    static func isPreview() -> Bool { stateSnapshot().isPreview }
    static func adsDisabled() async -> Bool { (await client.settingsSnapshot()).adsDisabled }
    static func setAdsDisabled(_ disabled: Bool) async -> Bool { do { try await client.setAdsDisabled(disabled); return true } catch { return false } }
    static func fetch(_ url: String) async -> Data? { guard let url = URL(string: url) else { return nil }; return try? await client.fetch(url) }
    private static func clientStorageDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("OpenDeezerKit/Downloads") ?? FileManager.default.temporaryDirectory
    }
}
