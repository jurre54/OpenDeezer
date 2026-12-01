/// A value-type playback queue with cursor-safe editing and repeat behavior.
public struct PlaybackQueue: Codable, Hashable, Sendable {
    public private(set) var tracks: [Track]
    public private(set) var currentIndex: Int?

    public init(tracks: [Track] = [], currentIndex: Int? = nil) {
        self.tracks = tracks
        self.currentIndex = tracks.isEmpty ? nil : min(max(currentIndex ?? 0, 0), tracks.count - 1)
    }

    public var current: Track? { currentIndex.map { tracks[$0] } }

    public mutating func replace(with tracks: [Track], startingAt index: Int = 0) {
        self.tracks = tracks
        currentIndex = tracks.isEmpty ? nil : min(max(index, 0), tracks.count - 1)
    }

    public mutating func insertNext(_ track: Track) {
        let position = min((currentIndex ?? -1) + 1, tracks.count)
        tracks.insert(track, at: position)
        if currentIndex == nil { currentIndex = position }
    }

    @discardableResult
    public mutating func remove(at index: Int) -> Track? {
        guard tracks.indices.contains(index) else { return nil }
        let removed = tracks.remove(at: index)
        guard !tracks.isEmpty else { currentIndex = nil; return removed }
        guard let currentIndex else { return removed }
        if index < currentIndex { self.currentIndex = currentIndex - 1 }
        else if index == currentIndex { self.currentIndex = min(index, tracks.count - 1) }
        return removed
    }

    public mutating func move(from source: Int, to destination: Int) -> Bool {
        guard tracks.indices.contains(source), (0...tracks.count).contains(destination) else { return false }
        let item = tracks.remove(at: source)
        let target = min(destination, tracks.count)
        tracks.insert(item, at: target)
        guard let currentIndex else { return true }
        if source == currentIndex { self.currentIndex = target }
        else if source < currentIndex && target >= currentIndex { self.currentIndex = currentIndex - 1 }
        else if source > currentIndex && target <= currentIndex { self.currentIndex = currentIndex + 1 }
        return true
    }

    public mutating func select(_ index: Int) -> Track? {
        guard tracks.indices.contains(index) else { return nil }
        currentIndex = index
        return tracks[index]
    }

    public mutating func advance(repeatMode: RepeatMode = .off, shuffle: Bool = false,
                                 using randomIndex: Int? = nil) -> Track? {
        guard !tracks.isEmpty else { return nil }
        if repeatMode == .one, let current { return current }
        if shuffle, tracks.count > 1 {
            let candidate = min(max(randomIndex ?? Int.random(in: 0..<tracks.count), 0), tracks.count - 1)
            currentIndex = candidate == currentIndex ? (candidate + 1) % tracks.count : candidate
        } else if let currentIndex, currentIndex + 1 < tracks.count {
            self.currentIndex = currentIndex + 1
        } else if repeatMode == .all {
            currentIndex = 0
        } else {
            return nil
        }
        return current
    }
}
