import Foundation

/// Everything the user has collected, as it is kept in `<data>/library.json`.
public struct Library: Codable, Sendable, Equatable {
  /// Raised when an older Musix could no longer read the file.
  public static let currentVersion = 1

  public struct Playlist: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var tracks: [Track] = []
    public var artwork: URL?
    /// The artwork came with the playlist, so it may be replaced; one the user chose may not.
    public var isArtworkAutomatic = false
    /// The Telegram chat or topic it mirrors.
    public var telegramKey: String?
    /// What makes it a smart playlist.
    public var rules: JSONValue?

    public init(id: String, title: String) {
      self.id = id
      self.title = title
    }
  }

  /// One listen, for the statistics. Kept apart from the song, which may be gone.
  public struct Play: Codable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String?
    public var length: Double?
    public var at: Date
  }

  public struct Following: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var artwork: URL?
    public var since: Date
    public var checked: Date?
    /// The releases already seen, so that only new ones are news.
    public var known: [String]
    public var isBaselined: Bool
  }

  public struct Queue: Codable, Sendable, Hashable {
    public var tracks: [Track] = []
    public var index: Int?
    /// In seconds.
    public var position: Double = 0
  }

  public var version = Library.currentVersion
  public var folders: [String] = []
  public var songs: [Track] = []
  public var favourites: [Track] = []
  /// Newest first.
  public var history: [Track] = []
  /// By song id. The epoch itself means played, but nobody knows when.
  public var lastPlayed: [String: Date] = [:]
  public var plays: [Play] = []
  public var playlists: [Playlist] = []
  public var following: [Following] = []
  /// By song id, in seconds.
  public var lyricOffsets: [String: Double] = [:]
  public var queue = Queue()

  public init() {}
}

extension Library {
  /// Notes that `track` is playing: in the history, among the plays, and as its last time.
  public mutating func recordPlay(of track: Track, at date: Date = .now) {
    lastPlayed[track.id] = date
    plays.append(
      Play(
        id: track.id, title: track.title, artist: track.artist, album: track.album.isEmpty ? nil : track.album,
        length: track.length, at: date))
    // Roughly a decade of ordinary listening, then the oldest fall away.
    if plays.count > 20_000 { plays.removeFirst(plays.count - 20_000) }
    history.removeAll { $0.id == track.id }
    history.insert(track, at: 0)
    if history.count > 200 { history.removeLast(history.count - 200) }
  }
}

/// Reads and writes `library.json`.
public struct LibraryFile: Sendable {
  public enum Problem: Error, Equatable {
    case unreadable
    /// Written by a newer Musix.
    case tooNew(Int)
  }

  public let url: URL

  public init(profile: Profile) { url = profile.data.appending(path: "library.json") }

  /// Nil when there is none yet. Throws when there is one that cannot be used, which must then not be written over.
  public func load() throws -> Library? {
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      throw Problem.unreadable
    }
    struct Version: Decodable { let version: Int }
    guard let version = try? Self.decoder.decode(Version.self, from: data).version else { throw Problem.unreadable }
    guard version <= Library.currentVersion else { throw Problem.tooNew(version) }
    do { return try Self.decoder.decode(Library.self, from: data) } catch { throw Problem.unreadable }
  }

  public func save(_ library: Library) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PrivateFile.write(try Self.encoder.encode(library), to: url)
  }

  private static var encoder: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }

  private static var decoder: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    return decoder
  }
}

/// A file only its owner can read, replaced whole or not at all.
enum PrivateFile {
  static func write(_ data: Data, to url: URL) throws {
    let temporary = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
    let descriptor = open(temporary.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    do {
      try handle.write(contentsOf: data)
      try handle.synchronize()
      try handle.close()
      guard rename(temporary.path(percentEncoded: false), url.path(percentEncoded: false)) == 0 else {
        throw CocoaError(.fileWriteUnknown)
      }
    } catch {
      unlink(temporary.path(percentEncoded: false))
      throw error
    }
  }
}
