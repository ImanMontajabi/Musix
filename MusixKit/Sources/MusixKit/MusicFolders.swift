import Foundation

/// The user's folders of music files, by way of the helper, which reads their tags with ffprobe.
public struct MusicFolders: Sendable {
  public struct Changes: Sendable, Equatable {
    /// New, or changed since they were read.
    public var files: [String]
    /// No longer there.
    public var missing: [String]
  }

  private let bridge: HelperBridge
  private let artwork: URL

  public init(bridge: HelperBridge, profile: Profile) {
    self.bridge = bridge
    artwork = profile.data.appending(path: "local-art", directoryHint: .isDirectory)
  }

  /// - Parameter known: the files already in the library, and the stamp each had when it was read.
  public func changes(in folders: [String], known: [String: String]) async throws -> Changes {
    struct Request: Encodable {
      let op = "scan-folders"
      let folders: [String]
      let known: [String: String]
    }
    struct Reply: Decodable {
      let files: [String]
      let missing: [String]
    }
    let reply: Reply = try await bridge.ask(Request(folders: folders, known: known), timeout: .seconds(120))
    return Changes(files: reply.files, missing: reply.missing)
  }

  /// How many `read` takes in one go.
  public static let batch = 4

  /// The songs in `files`. One that cannot be read is left out.
  public func read(_ files: [String]) async throws -> [Track] {
    struct Request: Encodable {
      let op = "local-files"
      let files: [String]
      let artDirectory: String
    }
    struct Reply: Decodable { let items: [JSONValue] }
    let request = Request(files: files, artDirectory: artwork.path(percentEncoded: false))
    let reply: Reply = try await bridge.ask(request, timeout: .seconds(120))
    return reply.items.compactMap { Track(local: $0) }
  }
}
