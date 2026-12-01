import Foundation

public enum OpenDeezerError: Error, LocalizedError, Sendable, Equatable {
    case invalidCredential
    case authenticationRequired
    case accountRejected(String)
    case network(String)
    case server(statusCode: Int, message: String)
    case decoding(String)
    case playback(String)
    case unavailable(String)
    case persistence(String)

    public var errorDescription: String? {
        switch self {
        case .invalidCredential: "The Deezer credential is empty or invalid."
        case .authenticationRequired: "Log in to Deezer before using this operation."
        case .accountRejected(let message): message
        case .network(let message): message
        case .server(let code, let message): "Deezer returned HTTP \(code): \(message)"
        case .decoding(let message): "Could not decode Deezer's response: \(message)"
        case .playback(let message): "Playback failed: \(message)"
        case .unavailable(let message): message
        case .persistence(let message): "Could not save local data: \(message)"
        }
    }
}
