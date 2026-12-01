import Foundation

actor LocalStore {
    let root: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    init(root: URL) throws {
        self.root = root
        do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        catch { throw OpenDeezerError.persistence(error.localizedDescription) }
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }
    func save<T: Encodable>(_ value: T, named name: String) throws {
        do {
            let data = try encoder.encode(value)
            try data.write(to: root.appendingPathComponent(name), options: .atomic)
        } catch { throw OpenDeezerError.persistence(error.localizedDescription) }
    }
    func load<T: Decodable>(_ type: T.Type, named name: String) throws -> T? {
        let url = root.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try decoder.decode(type, from: Data(contentsOf: url)) }
        catch { throw OpenDeezerError.persistence(error.localizedDescription) }
    }
    func appendHistory(_ entry: HistoryEntry) throws {
        let url = root.appendingPathComponent("history.jsonl")
        do {
            var data = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : Data()
            data.append(try encoder.encode(entry)); data.append(0x0A)
            try data.write(to: url, options: .atomic)
        } catch { throw OpenDeezerError.persistence(error.localizedDescription) }
    }
    func recentHistory(limit: Int) throws -> [HistoryEntry] {
        let url = root.appendingPathComponent("history.jsonl")
        guard let data = try? Data(contentsOf: url) else { return [] }
        let entries = data.split(separator: 0x0A).compactMap { try? decoder.decode(HistoryEntry.self, from: Data($0)) }.reversed()
        return limit > 0 ? Array(entries.prefix(limit)) : Array(entries)
    }
}
