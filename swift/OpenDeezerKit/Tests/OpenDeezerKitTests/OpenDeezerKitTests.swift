import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenDeezerKit

final class OpenDeezerKitTests: XCTestCase {
    func testTrackResponseMappingFromRepresentativeGatewayFixture() throws {
        let json = #"{"id":"42","name":"Song","durationMs":193000,"artists":[{"id":"7","name":"Artist"}],"albumName":"Record","artworkUrl":"https://example.test/cover.jpg","explicit":true}"#
        let track = try JSONDecoder().decode(Track.self, from: Data(json.utf8))
        XCTAssertEqual(track.id, "42")
        XCTAssertEqual(track.durationMilliseconds, 193_000)
        XCTAssertEqual(track.artistLine, "Artist")
        XCTAssertTrue(track.isExplicit)
    }

    func testTypedSettingsRoundTrip() throws {
        var settings = ClientSettings()
        settings.quality = .lossless
        settings.gaplessEnabled = false
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(ClientSettings.self, from: data), settings)
    }

    func testOlderSettingsFixtureGetsTypedEQDefaults() throws {
        let json = #"{"quality":"high","gaplessEnabled":false,"mediaCacheMegabytes":256}"#
        let settings = try JSONDecoder().decode(ClientSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.quality, .high)
        XCTAssertFalse(settings.gaplessEnabled)
        XCTAssertEqual(settings.equalizer.gainsDB, Array(repeating: 0, count: 10))
    }

    func testLocalStorePersistsSettingsAndNewestFirstHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        var settings = ClientSettings(); settings.quality = .high
        try await store.save(settings, named: "settings.json")
        let savedSettings = try await store.load(ClientSettings.self, named: "settings.json")
        XCTAssertEqual(savedSettings, settings)
        let older = HistoryEntry(trackID: "1", title: "Older", artist: "A", startedAt: Date(timeIntervalSince1970: 1))
        let newer = HistoryEntry(trackID: "2", title: "Newer", artist: "B", startedAt: Date(timeIntervalSince1970: 2))
        try await store.appendHistory(older); try await store.appendHistory(newer)
        let history = try await store.recentHistory(limit: 1)
        XCTAssertEqual(history.first?.trackID, "2")
    }

    func testPlaybackQueueKeepsCursorWithEditsAndRepeats() {
        let a = Track(id: "a", name: "A"), b = Track(id: "b", name: "B"), c = Track(id: "c", name: "C")
        var queue = PlaybackQueue(tracks: [a, b, c], currentIndex: 1)
        XCTAssertTrue(queue.move(from: 2, to: 0))
        XCTAssertEqual(queue.current?.id, "b")
        XCTAssertEqual(queue.advance(repeatMode: .all)?.id, "c")
        XCTAssertEqual(queue.advance(repeatMode: .one)?.id, "c")
        XCTAssertEqual(queue.remove(at: 0)?.id, "c")
        XCTAssertEqual(queue.current?.id, "a")
    }

    func testStripeKeyMatchesKnownAnswerAndIncrementalChunking() {
        XCTAssertEqual(DeezerStripeDecryptor.key("1").map { String(format: "%02x", $0) }.joined(),
                       "3464656e343a7d3a672c236a33696061")
        let bytes = Data(repeating: 0x5a, count: 6_144 + 13)
        var whole = DeezerStripeDecryptor(trackID: "1")
        let expected = whole.feed(bytes, finish: true)
        var incremental = DeezerStripeDecryptor(trackID: "1")
        var actual = Data()
        actual.append(incremental.feed(bytes.prefix(777)))
        actual.append(incremental.feed(bytes.dropFirst(777).prefix(2_400)))
        actual.append(incremental.feed(bytes.dropFirst(3_177), finish: true))
        XCTAssertEqual(actual, expected)
        XCTAssertEqual(expected.count, bytes.count)
    }

    func testClientRequiresAuthenticationBeforeAccountAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let client = try OpenDeezerClient(configuration: .init(storageDirectory: root))
        do {
            _ = try await client.account()
            XCTFail("Expected authenticationRequired")
        } catch let error as OpenDeezerError {
            XCTAssertEqual(error, .authenticationRequired)
        }
    }

    func testLoginMapsURLSessionFailureToNetworkError() async throws {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [FailingURLProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let client = try OpenDeezerClient(configuration: .init(storageDirectory: root), session: session)
        do {
            _ = try await client.login(credential: "not-empty")
            XCTFail("Expected a network failure")
        } catch let error as OpenDeezerError {
            guard case .network = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }
}

private final class FailingURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
