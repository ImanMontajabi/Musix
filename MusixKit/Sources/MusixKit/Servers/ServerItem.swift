import Foundation

/// A song, album, artist, playlist or genre on a music server.
public struct ServerItem: Sendable, Hashable, Identifiable {
  public enum Kind: String, Sendable { case song, album, artist, playlist, genre }

  /// The one 0.19.x gave it.
  public let id: String
  public let account: ServerAccount.ID
  /// The server's own id.
  public let remote: String
  public let kind: Kind
  public var title: String
  public var artist = ""
  public var artwork: URL?
  /// How many songs or albums are in it.
  public var count: Int?
  public var year: String?
  public var isStarred = false
  /// From 1 to 5, or 0 for none.
  public var rating = 0
  /// A playlist this account may change.
  public var isEditable = false
  /// Its place in a playlist, where the same song can be twice.
  var entry: String?
  /// What to play, for a song.
  public var track: Track?

  init(account: ServerAccount, remote: String, kind: Kind, title: String) {
    let prefix = account.kind == .subsonic ? "sub_" : "jf_"
    id = prefix + ServerAccount.hash("\(account.id)\n\(kind.rawValue)\n\(remote)")
    self.account = account.id
    self.remote = remote
    self.kind = kind
    self.title = title
  }

  /// A reference to a picture on a server, in the words of 0.19.x. It says nothing that lets anyone in.
  static func artwork(_ account: ServerAccount, _ image: String) -> URL? {
    var parts = URLComponents()
    parts.scheme = "sungcover"
    parts.host = account.kind == .subsonic ? "account" : "jellyfin"
    parts.path = "/\(account.id)/\(image)"
    return parts.url
  }
}

/// What can be looked at on a server.
public enum ServerBrowse: Sendable, Hashable {
  public enum AlbumOrder: String, Sendable, CaseIterable {
    case newest, recent, frequent, byName, byArtist

    /// Jellyfin does not count an album as played when its songs are.
    public static func all(for kind: ServerKind) -> [AlbumOrder] {
      kind == .subsonic ? allCases : [.newest, .byName, .byArtist]
    }
  }

  case albums(AlbumOrder)
  case artists
  case genres
  case genre(remote: String, name: String)
  case favourites
  case random
  case playlists
  case album(String)
  case artist(String)
  case playlist(String)
  case search(String, ServerItem.Kind)
}

public struct ServerPage: Sendable, Equatable {
  public var items: [ServerItem]
  /// There are others after these.
  public var hasMore = false
  public var title: String?
  public var artist: String?
  public var year: String?
  public var isEditable = false

  public init(items: [ServerItem], hasMore: Bool = false) {
    self.items = items
    self.hasMore = hasMore
  }
}

public struct ServerFolder: Sendable, Hashable, Identifiable {
  public let id: String
  public let name: String
}

/// What a server is told about the song that plays.
public enum PlaybackReport: Sendable, Equatable {
  case started
  /// In seconds.
  case at(Double, isPaused: Bool)
  /// Listened to long enough to count.
  case listened(since: Date)
  case stopped(at: Double)
}

/// The queue as another device left it.
public struct ServerQueue: Sendable, Equatable {
  public var tracks: [Track]
  public var index: Int
  /// In seconds.
  public var position: Double
}

/// One account on one server. Each speaks its own language; the rest of Musix knows only this.
protocol MusicServer: Sendable {
  var account: ServerAccount { get }

  func folders() async throws -> [ServerFolder]
  func browse(_ what: ServerBrowse, from offset: Int) async throws -> ServerPage
  /// The ids of all the songs with a star.
  func starred() async throws -> Set<Track.ID>
  func star(_ song: String, _ isStarred: Bool) async throws
  func rate(_ song: String, _ rating: Int) async throws

  func createPlaylist(named name: String) async throws
  func rename(_ playlist: String, to name: String) async throws
  func delete(_ playlist: String) async throws
  func add(_ songs: [String], to playlist: String) async throws
  func remove(_ rows: [(index: Int, item: ServerItem)], from playlist: String) async throws
  func setSongs(_ songs: [String], of playlist: String) async throws

  /// Where a song can be had. Without a bitrate it is the file as it is.
  func address(of song: String, bitrate: Int) throws -> StreamAddress
  func cover(_ image: String) throws -> URLRequest
  func report(_ report: PlaybackReport, of song: String) async throws

  /// Nil when the server has no place for one.
  func queue() async throws -> ServerQueue?
  func save(_ queue: [String], current: String?, position: Double) async throws
}
