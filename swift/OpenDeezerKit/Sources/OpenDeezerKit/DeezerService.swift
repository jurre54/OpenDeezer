import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MediaSource: Sendable { let url: URL; let format: AudioFormat; let gainDB: Double; let encrypted: Bool; let isPreview: Bool }

private struct GatewayEnvelope: Decodable {
    let error: JSONValue?
    let results: JSONValue?
}
private enum JSONValue: Decodable {
    case string(String), number(Double), object([String: JSONValue]), array([JSONValue]), bool(Bool), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode([String: JSONValue].self) { self = .object(x) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    var isEmptyError: Bool {
        switch self { case .null: true; case .array(let a): a.isEmpty; case .object(let o): o.isEmpty; default: false }
    }
    var text: String { switch self { case .string(let s): s; case .number(let n): String(Int64(n)); default: "" } }
}

actor DeezerService {
    private let session: URLSession
    private let gateway = URL(string: "https://www.deezer.com/ajax/gw-light.php")!
    private let rest = URL(string: "https://api.deezer.com")!
    private var arl: String?
    private var sid = ""
    private var apiToken = ""
    private var licenseToken = ""
    private var identity: Account?

    init(session: URLSession = .shared) { self.session = session }
    var account: Account? { identity }

    func login(arl: String) async throws -> Account {
        let token = arl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw OpenDeezerError.invalidCredential }
        OpenDeezerLog.write("Login started")
        self.arl = token
        var request = URLRequest(url: gateway.appending(queryItems: [
            URLQueryItem(name: "method", value: "deezer.getUserData"),
            URLQueryItem(name: "input", value: "3"), URLQueryItem(name: "api_version", value: "1.0"),
            URLQueryItem(name: "api_token", value: "")
        ]))
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("arl=\(token)", forHTTPHeaderField: "Cookie")
        request.setValue("Mozilla/5.0 OpenDeezer/0.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await perform(request)
        if let headers = (response as? HTTPURLResponse)?.allHeaderFields {
            sid = (headers["Set-Cookie"] as? String).flatMap { cookie in
                cookie.split(separator: ";").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("sid=") })
                    .map { String($0.dropFirst(4)) }
            } ?? ""
        }
        let root = try object(data)
        let results = root["results"] as? [String: Any] ?? [:]
        let user = results["USER"] as? [String: Any] ?? [:]
        let options = user["OPTIONS"] as? [String: Any] ?? [:]
        let id = string(user["USER_ID"])
        apiToken = string(results["checkForm"])
        licenseToken = string(options["license_token"])
        guard !apiToken.isEmpty, !id.isEmpty, id != "0" else {
            OpenDeezerLog.write("Login rejected: account response did not contain a valid user")
            throw OpenDeezerError.accountRejected("The ARL cookie has expired or is invalid.")
        }
        let hq = (options["web_hq"] as? Bool ?? false) || (options["mobile_hq"] as? Bool ?? false)
        let lossless = (options["web_lossless"] as? Bool ?? false) || (options["mobile_lossless"] as? Bool ?? false)
        let offers = results["OFFERS"] as? [[String: Any]] ?? []
        let offer = (offers.first?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (lossless ? "Deezer (HiFi)" : hq ? "Deezer Premium" : "Deezer Free")
        let account = Account(userID: id, name: string(user["BLOG_NAME"]).isEmpty ? string(user["FIRSTNAME"]) : string(user["BLOG_NAME"]),
                              offer: offer, canStreamHighQuality: hq, canStreamLossless: lossless)
        identity = account
        OpenDeezerLog.write("Login succeeded (userID=\(id), offer=\(offer))")
        return account
    }

    func logout() { arl = nil; sid = ""; apiToken = ""; licenseToken = ""; identity = nil }

    func search(_ query: String) async throws -> SearchResults {
        let trackRows = try await restCollection("/search", query: ["q": query, "limit": "40"])
        let albumRows = try await restCollection("/search/album", query: ["q": query, "limit": "20"])
        let artistRows = try await restCollection("/search/artist", query: ["q": query, "limit": "20"])
        let playlistRows = try await restCollection("/search/playlist", query: ["q": query, "limit": "20"])
        return SearchResults(tracks: trackRows.map(parseTrack), albums: albumRows.map(parseAlbum),
                             artists: artistRows.map(parseArtist), playlists: playlistRows.map(parsePlaylist))
    }

    func home() async throws -> Home {
        let tracks = try await flow()
        let lists = try await playlists()
        let chart = (try? object(await restData("/chart/0?limit=20"))) ?? [:]
        let albums = ((chart["albums"] as? [String: Any])?["data"] as? [[String: Any]] ?? []).map(parseAlbum)
        return Home(topTracks: Array(tracks.prefix(10)), topAlbums: albums, playlists: lists)
    }

    func favorites() async throws -> [Track] {
        try ensureLogin()
        let data = try await gatewayData(method: "favorite_song.getList", payload: ["user_id": identity!.userID, "nb": 200, "start": 0])
        return parseGatewayTracks(data)
    }
    func favoriteIDs() async throws -> Set<String> { Set(try await favorites().map(\.id)) }
    func playlists() async throws -> [Playlist] {
        try ensureLogin()
        let data = try await gatewayData(method: "deezer.pageProfile", payload: ["user_id": identity!.userID, "tab": "playlists", "nb": 100, "index": 0])
        let root = try object(data); let result = root["results"] as? [String: Any] ?? [:]
        let tab = result["TAB"] as? [String: Any] ?? [:]; let group = tab["playlists"] as? [String: Any] ?? [:]
        return (group["data"] as? [[String: Any]] ?? []).map { item in
            Playlist(id: string(item["PLAYLIST_ID"]), name: string(item["TITLE"]), trackCount: int(item["NB_SONG"]), artworkURL: coverURL(item["PLAYLIST_PICTURE"]))
        }
    }
    func playlistTracks(_ id: String) async throws -> [Track] {
        try ensureLogin()
        let data = try await gatewayData(method: "playlist.getSongs", payload: ["playlist_id": id, "nb": 200, "start": 0])
        return parseGatewayTracks(data)
    }
    func albumTracks(_ id: String) async throws -> [Track] { try parseTracks(await restCollection("/album/\(path(id))/tracks", query: ["limit": "100", "index": "0"])) }
    func flow() async throws -> [Track] {
        try ensureLogin()
        let data = try await gatewayData(method: "radio.getUserRadio", payload: ["user_id": identity!.userID])
        return parseGatewayTracks(data)
    }
    func trackMix(_ id: String) async throws -> [Track] {
        try ensureLogin(); return parseGatewayTracks(try await gatewayData(method: "song.getSearchTrackMix", payload: ["sng_id": id, "start_with_input_track": "true"]))
    }
    func artistMix(_ id: String) async throws -> [Track] {
        try ensureLogin(); return parseGatewayTracks(try await gatewayData(method: "smart.getSmartRadio", payload: ["art_id": id, "limit": 50]))
    }
    func artistTop(_ id: String) async throws -> [Track] { try parseTracks(await restCollection("/artist/\(path(id))/top", query: ["limit": "50"])) }
    func artistProfile(_ id: String) async throws -> ArtistProfile {
        let root = try object(await restData("/artist/\(path(id))"))
        let top = (try? await artistTop(id)) ?? []
        let albumObjects = (try? await restCollection("/artist/\(path(id))/albums", query: ["limit": "50"])) ?? []
        let relatedObjects = (try? await restCollection("/artist/\(path(id))/related", query: ["limit": "20"])) ?? []
        return ArtistProfile(artist: parseArtist(root), topTracks: top, albums: albumObjects.map(parseAlbum), relatedArtists: relatedObjects.map(parseArtist))
    }
    func charts() async throws -> Charts {
        let root = try object(await restData("/chart/0?limit=50"))
        return Charts(tracks: parseTracks(root["tracks"] as? [String: Any] ?? [:]),
                      albums: ((root["albums"] as? [String: Any])?["data"] as? [[String: Any]] ?? []).map(parseAlbum),
                      artists: ((root["artists"] as? [String: Any])?["data"] as? [[String: Any]] ?? []).map(parseArtist),
                      playlists: ((root["playlists"] as? [String: Any])?["data"] as? [[String: Any]] ?? []).map(parsePlaylist))
    }
    func lyrics(_ id: String) async throws -> Lyrics {
        try ensureLogin()
        let data = try await gatewayData(method: "song.getLyrics", payload: ["sng_id": id])
        let r = ((try object(data)["results"] as? [String: Any]) ?? [:])
        let sync = r["LYRICS_SYNC_JSON"] as? [[String: Any]] ?? []
        return Lyrics(plainText: string(r["LYRICS_TEXT"]), synchronizedLines: sync.map {
            LyricLine(timeMilliseconds: Int64(string($0["milliseconds"])) ?? 0, text: string($0["line"]))
        })
    }
    func searchPodcasts(_ query: String) async throws -> [Podcast] {
        let rows = try await restCollection("/search/podcast", query: ["q": query, "limit": "40"])
        return rows.map { Podcast(id: string($0["id"]), name: string($0["title"]), description: string($0["description"]), artworkURL: url($0["picture_medium"]), episodeCount: int($0["nb_episodes"])) }
    }
    func podcastEpisodes(_ id: String) async throws -> [Episode] {
        let podcast = (try? object(await restData("/podcast/\(path(id))"))) ?? [:]
        let podcastName = string(podcast["title"])
        let rows = try await restCollection("/podcast/\(path(id))/episodes", query: ["limit": "100", "index": "0"])
        return rows.map { Episode(id: string($0["id"]), title: string($0["title"]), description: string($0["description"]), artworkURL: url($0["picture_medium"]), durationMilliseconds: Int64(int($0["duration"]) * 1000), releaseDate: string($0["release_date"]), podcastName: podcastName) }
    }
    func addFavorite(_ id: String) async throws { try await mutate("favorite_song.add", ["SNG_ID": id]) }
    func removeFavorite(_ id: String) async throws { try await mutate("favorite_song.remove", ["SNG_ID": id]) }
    func addToPlaylist(_ playlist: String, track: String) async throws { try await mutate("playlist.addSongs", ["playlist_id": playlist, "songs": [[track, 0]]]) }
    func removeFromPlaylist(_ playlist: String, track: String) async throws { try await mutate("playlist.deleteSongs", ["playlist_id": playlist, "songs": [[track, 0]]]) }
    func createPlaylist(_ title: String) async throws -> String {
        let data = try await gatewayData(method: "playlist.create", payload: ["title": title, "description": "", "songs": [], "status": 0])
        let r = try object(data)["results"]
        let fields = r as? [String: Any] ?? [:]
        let id = string(fields["id"] ?? fields["PLAYLIST_ID"] ?? r)
        guard !id.isEmpty else { throw OpenDeezerError.decoding("playlist.create did not return an ID") }
        return id
    }
    func renamePlaylist(_ id: String, title: String) async throws { try await mutate("playlist.update", ["playlist_id": id, "title": title]) }
    func deletePlaylist(_ id: String) async throws { try await mutate("playlist.delete", ["playlist_id": id]) }

    func resolveTrack(_ trackID: String, quality: AudioQuality) async throws -> MediaSource {
        OpenDeezerLog.write("Resolving track media (trackID=\(trackID), quality=\(quality))")
        try ensureLogin()
        let trackData = try await gatewayData(method: "song.getData", payload: ["sng_id": trackID])
        let trackRoot = try object(trackData)["results"] as? [String: Any] ?? [:]
        let trackToken = string(trackRoot["TRACK_TOKEN"])
        let gain = Double(string(trackRoot["GAIN"])) ?? 0
        guard !trackToken.isEmpty else { throw OpenDeezerError.unavailable("No media token is available for this track.") }
        let account = identity!
        var formats = [[String: String]]()
        if quality == .lossless && account.canStreamLossless { formats.append(["cipher": "BF_CBC_STRIPE", "format": "FLAC"]) }
        if quality != .standard && account.canStreamHighQuality { formats.append(["cipher": "BF_CBC_STRIPE", "format": "MP3_320"]) }
        formats.append(contentsOf: [["cipher": "BF_CBC_STRIPE", "format": "MP3_128"],
                                    ["cipher": "BF_CBC_STRIPE", "format": "MP3_64"],
                                    ["cipher": "BF_CBC_STRIPE", "format": "MP3_MISC"]])
        let body: [String: Any] = ["license_token": licenseToken,
                                   "media": [["type": "FULL", "formats": formats]],
                                   "track_tokens": [trackToken]]
        var request = URLRequest(url: URL(string: "https://media.deezer.com/v1/get_url")!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, _) = try await perform(request)
        let root = try object(data)
        if let item = (root["data"] as? [[String: Any]])?.first,
           let media = (item["media"] as? [[String: Any]])?.first,
           let raw = ((media["sources"] as? [[String: Any]])?.first)?["url"] as? String,
           let url = URL(string: raw) {
            let source = MediaSource(url: url, format: AudioFormat(rawValue: string(media["format"])) ?? .unknown,
                                     gainDB: gain, encrypted: true, isPreview: false)
            OpenDeezerLog.write("Track media resolved (trackID=\(trackID), format=\(source.format), encrypted=true)")
            return source
        }
        let previewRoot = try object(await restData("/track/\(path(trackID))"))
        if let raw = previewRoot["preview"] as? String, let url = URL(string: raw), !raw.isEmpty {
            OpenDeezerLog.write("Using preview media (trackID=\(trackID), format=mp3_128)")
            return MediaSource(url: url, format: .mp3_128, gainDB: gain, encrypted: false, isPreview: true)
        }
        throw OpenDeezerError.unavailable("No playable media is available for this account.")
    }

    func resolveEpisode(_ episodeID: String) async throws -> MediaSource {
        try ensureLogin()
        let data = try await gatewayData(method: "episode.getData", payload: ["episode_id": episodeID])
        let root = try object(data)
        let result = root["results"] as? [String: Any] ?? [:]
        let direct = result.first { key, value in
            let upper = key.uppercased()
            return (upper.contains("STREAM") || upper.contains("MEDIA") || upper.contains("URL")) &&
                !upper.contains("PICTURE") && !upper.contains("COVER") &&
                (value as? String)?.hasPrefix("http") == true
        }?.value as? String
        guard let direct, let url = URL(string: direct) else {
            throw OpenDeezerError.unavailable("No episode stream was returned.")
        }
        return MediaSource(url: url, format: .mp3_128, gainDB: 0, encrypted: false, isPreview: false)
    }

    func download(_ source: MediaSource) async throws -> Data {
        OpenDeezerLog.write("Media download started (host=\(source.url.host ?? "unknown"), format=\(source.format))")
        let (data, _) = try await perform(URLRequest(url: source.url))
        OpenDeezerLog.write("Media download completed (bytes=\(data.count), format=\(source.format))")
        return data
    }

    private func mutate(_ method: String, _ payload: [String: Any]) async throws { try ensureLogin(); _ = try await gatewayData(method: method, payload: payload) }
    private func ensureLogin() throws { guard identity != nil, !apiToken.isEmpty else { throw OpenDeezerError.authenticationRequired } }
    private func gatewayData(method: String, payload: [String: Any]) async throws -> Data {
        try ensureLogin()
        let body = try JSONSerialization.data(withJSONObject: payload)
        func makeRequest() throws -> URLRequest {
            var c = URLComponents(url: gateway, resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "method", value: method), URLQueryItem(name: "input", value: "3"),
                            URLQueryItem(name: "api_version", value: "1.0"), URLQueryItem(name: "api_token", value: apiToken)]
            var request = URLRequest(url: c.url!); request.httpMethod = "POST"; request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("arl=\(arl ?? ""); sid=\(sid)", forHTTPHeaderField: "Cookie")
            return request
        }
        var (data, _) = try await perform(makeRequest())
        let envelope = try? JSONDecoder().decode(GatewayEnvelope.self, from: data)
        if let error = envelope?.error, !error.isEmptyError {
            let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            if String(describing: message).contains("TOKEN") {
                _ = try await login(arl: arl ?? "")
                (data, _) = try await perform(makeRequest())
            } else { throw OpenDeezerError.server(statusCode: 200, message: String(describing: error)) }
        }
        return data
    }
    private func restData(_ path: String) async throws -> Data {
        guard let url = URL(string: path.hasPrefix("http") ? path : path, relativeTo: rest)?.absoluteURL else {
            throw OpenDeezerError.unavailable("Invalid Deezer API URL")
        }
        var req = URLRequest(url: url); req.setValue("Mozilla/5.0 OpenDeezer/0.1", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await perform(req)
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let error = root["error"] as? [String: Any] {
            throw OpenDeezerError.server(statusCode: int(error["code"]), message: string(error["message"]))
        }
        return data
    }
    private func restCollection(_ path: String, query: [String: String]) async throws -> [[String: Any]] {
        var components = URLComponents(url: rest.appending(path: path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        return try collection(try await restData(components.url!.absoluteString))
    }
    private func perform(_ originalRequest: URLRequest) async throws -> (Data, URLResponse) {
        var request = originalRequest
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue("Mozilla/5.0 OpenDeezer/0.1", forHTTPHeaderField: "User-Agent")
        }
        let startedAt = Date()
        let url = request.url
        let endpoint = "\(url?.host ?? "unknown")\(url?.path ?? "")"
        OpenDeezerLog.write("HTTP started (\(request.httpMethod ?? "GET") \(endpoint))")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw OpenDeezerError.network("Invalid response") }
            guard (200..<300).contains(http.statusCode) else {
                OpenDeezerLog.write("HTTP failed (\(request.httpMethod ?? "GET") \(endpoint), status=\(http.statusCode), bytes=\(data.count), elapsedMs=\(Int(Date().timeIntervalSince(startedAt) * 1000)))")
                let message = String(data: data.prefix(512), encoding: .utf8) ?? "Request failed"
                throw OpenDeezerError.server(statusCode: http.statusCode, message: message)
            }
            OpenDeezerLog.write("HTTP completed (\(request.httpMethod ?? "GET") \(endpoint), status=\(http.statusCode), bytes=\(data.count), elapsedMs=\(Int(Date().timeIntervalSince(startedAt) * 1000)))")
            return (data, response)
        } catch let error as OpenDeezerError {
            OpenDeezerLog.write("HTTP error (\(endpoint)): \(error.localizedDescription)")
            throw error
        } catch {
            OpenDeezerLog.write("HTTP network error (\(endpoint)): \(error.localizedDescription)")
            throw OpenDeezerError.network(error.localizedDescription)
        }
    }

    private func object(_ data: Data) throws -> [String: Any] {
        do { guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw OpenDeezerError.decoding("Expected an object") }; return value }
        catch let e as OpenDeezerError { throw e } catch { throw OpenDeezerError.decoding(error.localizedDescription) }
    }
    private func collection(_ data: Data) throws -> [[String: Any]] {
        let root = try object(data); return root["data"] as? [[String: Any]] ?? []
    }
    private func parseTracks(_ rows: [[String: Any]]) -> [Track] { rows.map(parseTrack) }
    private func parseTracks(_ root: [String: Any]) -> [Track] { (root["data"] as? [[String: Any]] ?? []).map(parseTrack) }
    private func parseTrack(_ row: [String: Any]) -> Track {
        let artist = row["artist"] as? [String: Any] ?? [:], album = row["album"] as? [String: Any] ?? [:]
        let artists: [Artist]
        if let list = row["ARTISTS"] as? [[String: Any]], !list.isEmpty { artists = list.map { Artist(id: string($0["ART_ID"]), name: string($0["ART_NAME"])) } }
        else { artists = [Artist(id: string(row["ART_ID"] ?? artist["id"]), name: string(row["ART_NAME"] ?? artist["name"]))].filter { !$0.name.isEmpty } }
        let duration = int(row["duration"] ?? row["DURATION"])
        return Track(id: string(row["id"] ?? row["SNG_ID"]), name: string(row["title"] ?? row["SNG_TITLE"]),
                     durationMilliseconds: Int64(duration * 1000), artists: artists,
                     albumName: string(row["ALB_TITLE"] ?? album["title"]),
                     artworkURL: coverURL(row["ALB_PICTURE"] ?? album["cover_medium"]),
                     isExplicit: int(row["EXPLICIT_LYRICS"] ?? row["explicit_lyrics"]) != 0,
                     trackNumber: int(row["track_position"]) > 0 ? int(row["track_position"]) : nil,
                     releaseYear: String(string(row["release_date"]).prefix(4)))
    }
    private func parseGatewayTracks(_ data: Data) -> [Track] {
        guard let root = try? object(data), let result = root["results"] else { return [] }
        if let obj = result as? [String: Any] { return (obj["data"] as? [[String: Any]] ?? []).map(parseTrack) }
        if let list = result as? [[String: Any]] { return list.map(parseTrack) }
        return []
    }
    private func parseAlbum(_ row: [String: Any]) -> Album {
        let artist = row["artist"] as? [String: Any] ?? [:]
        return Album(id: string(row["id"]), name: string(row["title"] ?? row["name"]),
                     artists: [Artist(id: string(artist["id"]), name: string(artist["name"]))].filter { !$0.name.isEmpty },
                     artworkURL: coverURL(row["cover_medium"] ?? row["ALB_PICTURE"]))
    }
    private func parseArtist(_ row: [String: Any]) -> ArtistInfo {
        ArtistInfo(id: string(row["id"] ?? row["ART_ID"]), name: string(row["name"] ?? row["ART_NAME"]),
                   artworkURL: url(row["picture_medium"] ?? row["ART_PICTURE"]), fanCount: int(row["nb_fan"]))
    }
    private func parsePlaylist(_ row: [String: Any]) -> Playlist {
        let user = row["user"] as? [String: Any] ?? [:]
        return Playlist(id: string(row["id"] ?? row["PLAYLIST_ID"]), name: string(row["title"] ?? row["TITLE"]),
                        owner: string(user["name"]), trackCount: int(row["nb_tracks"] ?? row["NB_SONG"]),
                        artworkURL: coverURL(row["picture_medium"] ?? row["PLAYLIST_PICTURE"]))
    }
    private func string(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }
    private func int(_ value: Any?) -> Int { Int(string(value)) ?? 0 }
    private func url(_ value: Any?) -> URL? { URL(string: string(value)).flatMap { $0.scheme == nil ? nil : $0 } }
    private func coverURL(_ value: Any?) -> URL? {
        let id = string(value); guard !id.isEmpty else { return url(value) }
        if id.hasPrefix("http") { return URL(string: id) }
        return URL(string: "https://e-cdn-images.dzcdn.net/images/cover/\(id)/500x500-000000-80-0-0.jpg")
    }
    private func path(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value }
}
