import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(AVFoundation)
/// Feeds AVPlayer decrypted bytes as they arrive, while keeping a seekable temporary copy.
final class DeezerStreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "OpenDeezerKit.stream-loader")
    let assetURL: URL

    private let sourceURL: URL
    private let trackID: String
    private let encrypted: Bool
    private let format: AudioFormat
    private let fileURL: URL
    private var writer: FileHandle
    private var requests: [AVAssetResourceLoadingRequest] = []
    private var transfer: Task<Void, Never>?
    private var responseReceived = false
    private var contentLength: Int64 = -1
    private var availableBytes: Int64 = 0
    private var completed = false
    private var failure: Error?

    init(sourceURL: URL, trackID: String, encrypted: Bool, format: AudioFormat, storageDirectory: URL) throws {
        self.sourceURL = sourceURL
        self.trackID = trackID
        self.encrypted = encrypted
        self.format = format
        let directory = storageDirectory.appendingPathComponent("Streaming", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("\(UUID().uuidString).\(format == .flac ? "flac" : "mp3")")
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        writer = try FileHandle(forWritingTo: fileURL)
        var components = URLComponents(url: sourceURL, resolvingAgainstBaseURL: false)!
        components.scheme = "opendeezer-stream"
        assetURL = components.url!
        super.init()
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        requests.append(loadingRequest)
        pumpRequests()
        if transfer == nil {
            transfer = Task { await fetch() }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        requests.removeAll { $0 === loadingRequest }
    }

    func cancel() {
        transfer?.cancel()
        transfer = nil
        queue.sync {
            try? writer.close()
            try? FileManager.default.removeItem(at: fileURL)
            requests.forEach { $0.finishLoading(with: CancellationError()) }
            requests.removeAll()
        }
    }

    private func fetch() async {
        let startedAt = Date()
        var request = URLRequest(url: sourceURL)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("Mozilla/5.0 OpenDeezer/0.1", forHTTPHeaderField: "User-Agent")
        OpenDeezerLog.write("Stream request started (trackID=\(trackID), host=\(sourceURL.host ?? "unknown"), format=\(format))")
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw OpenDeezerError.network("Invalid media response") }
            guard (200..<300).contains(http.statusCode) else {
                throw OpenDeezerError.server(statusCode: http.statusCode, message: "Media request failed")
            }
            await receiveResponse(http)

            var decryptor = DeezerStripeDecryptor(trackID: trackID)
            var incoming = Data()
            incoming.reserveCapacity(16_384)
            var firstOutput = true
            for try await byte in bytes {
                try Task.checkCancellation()
                incoming.append(byte)
                guard incoming.count >= 4_096 else { continue }
                let clear = encrypted ? decryptor.feed(incoming) : incoming
                incoming.removeAll(keepingCapacity: true)
                if !clear.isEmpty {
                    if firstOutput {
                        firstOutput = false
                        OpenDeezerLog.write("First playable stream bytes ready (trackID=\(trackID), bytes=\(clear.count), elapsedMs=\(Int(Date().timeIntervalSince(startedAt) * 1000)))")
                    }
                    await append(clear)
                }
            }
            let tail = encrypted ? decryptor.feed(incoming, finish: true) : incoming
            await append(tail, finished: true)
            OpenDeezerLog.write("Stream completed (trackID=\(trackID), elapsedMs=\(Int(Date().timeIntervalSince(startedAt) * 1000)))")
        } catch is CancellationError {
            await finish(CancellationError())
        } catch {
            OpenDeezerLog.write("Stream failed (trackID=\(trackID)): \(error.localizedDescription)")
            await finish(error)
        }
    }

    private func receiveResponse(_ response: HTTPURLResponse) async {
        await onQueue {
            self.responseReceived = true
            self.contentLength = response.expectedContentLength
            self.pumpRequests()
        }
    }

    private func append(_ data: Data, finished: Bool = false) async {
        await onQueue {
            do {
                if !data.isEmpty {
                    try self.writer.write(contentsOf: data)
                    self.availableBytes += Int64(data.count)
                }
                if finished {
                    self.completed = true
                    if self.contentLength < 0 { self.contentLength = self.availableBytes }
                    try? self.writer.close()
                }
                self.pumpRequests()
            } catch {
                self.failure = error
                self.completed = true
                self.pumpRequests()
            }
        }
    }

    private func finish(_ error: Error) async {
        await onQueue {
            self.failure = error
            self.completed = true
            self.pumpRequests()
        }
    }

    private func onQueue(_ body: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            queue.async {
                body()
                continuation.resume()
            }
        }
    }

    private func pumpRequests() {
        var index = requests.count - 1
        while index >= 0 {
            let request = requests[index]
            if let error = failure {
                request.finishLoading(with: error)
                requests.remove(at: index)
                index -= 1
                continue
            }
            guard responseReceived else { index -= 1; continue }

            if let information = request.contentInformationRequest {
                information.contentType = format == .flac ? "org.xiph.flac" : "public.mp3"
                information.contentLength = contentLength
                information.isByteRangeAccessSupported = contentLength > 0
            }

            guard let dataRequest = request.dataRequest else {
                request.finishLoading()
                requests.remove(at: index)
                index -= 1
                continue
            }

            let start = max(dataRequest.requestedOffset, dataRequest.currentOffset)
            let availableEnd = availableBytes
            if start < availableEnd {
                let availableCount = availableEnd - start
                let requestedEnd = dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
                let wantedCount = dataRequest.requestsAllDataToEndOfResource
                    ? availableCount
                    : min(availableCount, max(0, requestedEnd - start))
                if wantedCount > 0, let data = read(offset: start, count: Int(wantedCount)) {
                    dataRequest.respond(with: data)
                }
            }

            let requestEnd = dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
            let satisfied = !dataRequest.requestsAllDataToEndOfResource && dataRequest.currentOffset >= requestEnd
            let reachedEnd = dataRequest.requestsAllDataToEndOfResource && completed && dataRequest.currentOffset >= availableBytes
            if satisfied || reachedEnd || (completed && dataRequest.currentOffset >= availableBytes) {
                request.finishLoading()
                requests.remove(at: index)
            }
            index -= 1
        }
    }

    private func read(offset: Int64, count: Int) -> Data? {
        guard let reader = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? reader.close() }
        do {
            try reader.seek(toOffset: UInt64(offset))
            return try reader.read(upToCount: count)
        } catch { return nil }
    }
}
#endif
