import Foundation

public struct Artist: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct Track: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let durationMilliseconds: Int64
    public let artists: [Artist]
    public let albumName: String
    public let artworkURL: URL?
    public let isExplicit: Bool
    public let trackNumber: Int?
    public let releaseYear: String?

    public init(id: String, name: String, durationMilliseconds: Int64 = 0,
                artists: [Artist] = [], albumName: String = "", artworkURL: URL? = nil,
                isExplicit: Bool = false, trackNumber: Int? = nil, releaseYear: String? = nil) {
        self.id = id; self.name = name; self.durationMilliseconds = durationMilliseconds
        self.artists = artists; self.albumName = albumName; self.artworkURL = artworkURL
        self.isExplicit = isExplicit; self.trackNumber = trackNumber; self.releaseYear = releaseYear
    }
    public var artistLine: String { artists.map(\.name).joined(separator: ", ") }
    public var artistID: String? { artists.first?.id }

    private enum CodingKeys: String, CodingKey {
        case id, name, artists, albumName, artworkURL, isExplicit, trackNumber, releaseYear
        case durationMilliseconds, durationMs, artworkUrl, explicit
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        durationMilliseconds = try values.decodeIfPresent(Int64.self, forKey: .durationMilliseconds)
            ?? values.decodeIfPresent(Int64.self, forKey: .durationMs) ?? 0
        artists = try values.decodeIfPresent([Artist].self, forKey: .artists) ?? []
        albumName = try values.decodeIfPresent(String.self, forKey: .albumName) ?? ""
        artworkURL = try values.decodeIfPresent(URL.self, forKey: .artworkURL)
            ?? values.decodeIfPresent(URL.self, forKey: .artworkUrl)
        isExplicit = try values.decodeIfPresent(Bool.self, forKey: .isExplicit)
            ?? values.decodeIfPresent(Bool.self, forKey: .explicit) ?? false
        trackNumber = try values.decodeIfPresent(Int.self, forKey: .trackNumber)
        releaseYear = try values.decodeIfPresent(String.self, forKey: .releaseYear)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(durationMilliseconds, forKey: .durationMilliseconds)
        try values.encode(artists, forKey: .artists)
        try values.encode(albumName, forKey: .albumName)
        try values.encodeIfPresent(artworkURL, forKey: .artworkURL)
        try values.encode(isExplicit, forKey: .isExplicit)
        try values.encodeIfPresent(trackNumber, forKey: .trackNumber)
        try values.encodeIfPresent(releaseYear, forKey: .releaseYear)
    }
}

public struct Album: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let artists: [Artist]
    public let artworkURL: URL?
    public init(id: String, name: String, artists: [Artist] = [], artworkURL: URL? = nil) {
        self.id = id; self.name = name; self.artists = artists; self.artworkURL = artworkURL
    }
}

public struct ArtistInfo: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let artworkURL: URL?
    public let fanCount: Int
    public init(id: String, name: String, artworkURL: URL? = nil, fanCount: Int = 0) {
        self.id = id; self.name = name; self.artworkURL = artworkURL; self.fanCount = fanCount
    }
}

public struct Playlist: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let owner: String
    public let trackCount: Int
    public let artworkURL: URL?
    public init(id: String, name: String, owner: String = "", trackCount: Int = 0, artworkURL: URL? = nil) {
        self.id = id; self.name = name; self.owner = owner; self.trackCount = trackCount; self.artworkURL = artworkURL
    }
}

public struct Account: Codable, Hashable, Sendable {
    public let userID: String
    public let name: String
    public let offer: String
    public let canStreamHighQuality: Bool
    public let canStreamLossless: Bool
    public var isPremium: Bool { canStreamHighQuality || canStreamLossless }
    public init(userID: String, name: String, offer: String, canStreamHighQuality: Bool, canStreamLossless: Bool) {
        self.userID = userID; self.name = name; self.offer = offer
        self.canStreamHighQuality = canStreamHighQuality; self.canStreamLossless = canStreamLossless
    }
}

public struct SearchResults: Codable, Hashable, Sendable {
    public let tracks: [Track]
    public let albums: [Album]
    public let artists: [ArtistInfo]
    public let playlists: [Playlist]
    public init(tracks: [Track] = [], albums: [Album] = [], artists: [ArtistInfo] = [], playlists: [Playlist] = []) {
        self.tracks = tracks; self.albums = albums; self.artists = artists; self.playlists = playlists
    }
}

public struct Home: Codable, Hashable, Sendable {
    public let topTracks: [Track]
    public let topAlbums: [Album]
    public let playlists: [Playlist]
    public init(topTracks: [Track] = [], topAlbums: [Album] = [], playlists: [Playlist] = []) {
        self.topTracks = topTracks; self.topAlbums = topAlbums; self.playlists = playlists
    }
}

public struct ArtistProfile: Codable, Hashable, Sendable {
    public let artist: ArtistInfo
    public let topTracks: [Track]
    public let albums: [Album]
    public let relatedArtists: [ArtistInfo]
    public init(artist: ArtistInfo, topTracks: [Track] = [], albums: [Album] = [], relatedArtists: [ArtistInfo] = []) {
        self.artist = artist; self.topTracks = topTracks; self.albums = albums; self.relatedArtists = relatedArtists
    }
}

public struct Charts: Codable, Hashable, Sendable {
    public let tracks: [Track]
    public let albums: [Album]
    public let artists: [ArtistInfo]
    public let playlists: [Playlist]
    public init(tracks: [Track] = [], albums: [Album] = [], artists: [ArtistInfo] = [], playlists: [Playlist] = []) {
        self.tracks = tracks; self.albums = albums; self.artists = artists; self.playlists = playlists
    }
}

public struct LyricLine: Codable, Hashable, Sendable { public let timeMilliseconds: Int64; public let text: String }
public struct Lyrics: Codable, Hashable, Sendable {
    public let plainText: String
    public let synchronizedLines: [LyricLine]
    public init(plainText: String = "", synchronizedLines: [LyricLine] = []) { self.plainText = plainText; self.synchronizedLines = synchronizedLines }
}
public struct Podcast: Codable, Hashable, Identifiable, Sendable {
    public let id: String; public let name: String; public let description: String; public let artworkURL: URL?; public let episodeCount: Int
    public init(id: String, name: String, description: String = "", artworkURL: URL? = nil, episodeCount: Int = 0) {
        self.id = id; self.name = name; self.description = description; self.artworkURL = artworkURL; self.episodeCount = episodeCount
    }
}
public struct Episode: Codable, Hashable, Identifiable, Sendable {
    public let id: String; public let title: String; public let description: String; public let artworkURL: URL?
    public let durationMilliseconds: Int64; public let releaseDate: String; public let podcastName: String
    public init(id: String, title: String, description: String = "", artworkURL: URL? = nil, durationMilliseconds: Int64 = 0, releaseDate: String = "", podcastName: String = "") {
        self.id = id; self.title = title; self.description = description; self.artworkURL = artworkURL
        self.durationMilliseconds = durationMilliseconds; self.releaseDate = releaseDate; self.podcastName = podcastName
    }
}

public enum AudioQuality: String, Codable, CaseIterable, Sendable { case standard, high, lossless }
public enum RepeatMode: String, Codable, Sendable { case off, all, one }
public enum PlayerStatus: String, Codable, Sendable { case stopped, loading, playing, paused, finished, failed }
public enum AudioFormat: String, Codable, Sendable { case mp3_64 = "MP3_64", mp3_128 = "MP3_128", mp3_256 = "MP3_256", mp3_320 = "MP3_320", flac = "FLAC", unknown }

public struct PlaybackSnapshot: Codable, Hashable, Sendable {
    public let status: PlayerStatus
    public let currentTrack: Track?
    public let positionMilliseconds: Int64
    public let durationMilliseconds: Int64
    public let volume: Double
    public let format: AudioFormat?
    public let isPreview: Bool
    public let repeatMode: RepeatMode
    public let isShuffled: Bool
    public let queue: [Track]
    public let queueIndex: Int?
    public init(status: PlayerStatus = .stopped, currentTrack: Track? = nil, positionMilliseconds: Int64 = 0,
                durationMilliseconds: Int64 = 0, volume: Double = 1, format: AudioFormat? = nil,
                isPreview: Bool = false, repeatMode: RepeatMode = .off, isShuffled: Bool = false,
                queue: [Track] = [], queueIndex: Int? = nil) {
        self.status = status; self.currentTrack = currentTrack; self.positionMilliseconds = positionMilliseconds
        self.durationMilliseconds = durationMilliseconds; self.volume = volume; self.format = format
        self.isPreview = isPreview; self.repeatMode = repeatMode; self.isShuffled = isShuffled
        self.queue = queue; self.queueIndex = queueIndex
    }
}

public struct EqualizerSettings: Codable, Hashable, Sendable {
    public static let frequencies: [Double] = [31.5, 63, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    public static let presetNames = ["flat", "bass-boost", "bass-reducer", "treble-boost", "vocal", "rock", "pop", "jazz", "classical", "electronic"]
    public var enabled = false
    public var mono = false
    public var preampDB = 0.0
    public var gainsDB = Array(repeating: 0.0, count: 10)
    public var preset = "flat"
    public init() {}

    private enum CodingKeys: String, CodingKey { case enabled, mono, preampDB, gainsDB, preset }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        mono = try values.decodeIfPresent(Bool.self, forKey: .mono) ?? false
        preampDB = try values.decodeIfPresent(Double.self, forKey: .preampDB) ?? 0
        gainsDB = try values.decodeIfPresent([Double].self, forKey: .gainsDB) ?? Array(repeating: 0, count: 10)
        preset = try values.decodeIfPresent(String.self, forKey: .preset) ?? "flat"
    }
}

public struct EqualizerState: Codable, Hashable, Sendable {
    public let enabled: Bool
    public let mono: Bool
    public let preampDB: Double
    public let gainsDB: [Double]
    public let preset: String
    public let bands: [Double]
    public let presets: [String]
    public init(settings: EqualizerSettings) {
        enabled = settings.enabled; mono = settings.mono; preampDB = settings.preampDB
        gainsDB = settings.gainsDB; preset = settings.preset
        bands = EqualizerSettings.frequencies; presets = EqualizerSettings.presetNames
    }
}

public struct ClientSettings: Codable, Hashable, Sendable {
    public var quality: AudioQuality = .standard
    public var replayGainEnabled = false
    public var gaplessEnabled = true
    public var crossfadeMilliseconds = 0
    public var mediaCacheMegabytes = 512
    public var adsDisabled = false
    public var equalizer = EqualizerSettings()
    public init() {}

    private enum CodingKeys: String, CodingKey { case quality, replayGainEnabled, gaplessEnabled, crossfadeMilliseconds, mediaCacheMegabytes, adsDisabled, equalizer }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        quality = try values.decodeIfPresent(AudioQuality.self, forKey: .quality) ?? .standard
        replayGainEnabled = try values.decodeIfPresent(Bool.self, forKey: .replayGainEnabled) ?? false
        gaplessEnabled = try values.decodeIfPresent(Bool.self, forKey: .gaplessEnabled) ?? true
        crossfadeMilliseconds = try values.decodeIfPresent(Int.self, forKey: .crossfadeMilliseconds) ?? 0
        mediaCacheMegabytes = try values.decodeIfPresent(Int.self, forKey: .mediaCacheMegabytes) ?? 512
        adsDisabled = try values.decodeIfPresent(Bool.self, forKey: .adsDisabled) ?? false
        equalizer = try values.decodeIfPresent(EqualizerSettings.self, forKey: .equalizer) ?? EqualizerSettings()
    }
}

public struct HistoryEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: String { "\(trackID)-\(startedAt.timeIntervalSince1970)" }
    public let trackID: String; public let title: String; public let artist: String; public let album: String
    public let mediaKind: String; public let startedAt: Date; public let durationPlayedSeconds: Int64
    public init(trackID: String, title: String, artist: String, album: String = "", mediaKind: String = "track", startedAt: Date = .now, durationPlayedSeconds: Int64 = 0) {
        self.trackID = trackID; self.title = title; self.artist = artist; self.album = album
        self.mediaKind = mediaKind; self.startedAt = startedAt; self.durationPlayedSeconds = durationPlayedSeconds
    }
}
public struct HistoryStats: Codable, Hashable, Sendable {
    public let topTracks: [TrackHistoryStat]; public let topArtists: [ArtistHistoryStat]; public let totalSeconds: Int64
    public init(topTracks: [TrackHistoryStat] = [], topArtists: [ArtistHistoryStat] = [], totalSeconds: Int64 = 0) {
        self.topTracks = topTracks; self.topArtists = topArtists; self.totalSeconds = totalSeconds
    }
}
public struct TrackHistoryStat: Codable, Hashable, Identifiable, Sendable {
    public var id: String { trackID }; public let trackID: String; public let title: String; public let artist: String; public let plays: Int; public let totalSeconds: Int64
}
public struct ArtistHistoryStat: Codable, Hashable, Identifiable, Sendable {
    public var id: String { artist }; public let artist: String; public let plays: Int; public let totalSeconds: Int64
}
public struct UpdateInfo: Codable, Hashable, Sendable { public let available: Bool; public let version: String; public let url: URL? }
public struct Device: Codable, Hashable, Identifiable, Sendable { public var id: String { address }; public let name: String; public let address: String }
public struct DownloadSummary: Codable, Hashable, Sendable { public let saved: Int; public let failed: Int; public let directory: URL }
public struct RemoteInfo: Codable, Hashable, Sendable { public let enabled: Bool; public let address: String; public let pairingCode: String?; public let qrCodePNG: Data? }
