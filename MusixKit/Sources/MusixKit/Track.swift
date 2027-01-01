import Foundation

/// A song, wherever it comes from. The id is the one 0.19.x gave it, so that whatever refers to a song still does.
public struct Track: Codable, Sendable, Hashable, Identifiable {
  public enum Origin: Codable, Sendable, Hashable {
    case youtube(video: String)
    /// A file of the user's own. `stamp` changes when the file does.
    case file(path: String, stamp: String)
    case telegram(chat: String, message: String)
    /// A song on a Subsonic or Jellyfin server; `account` tells two servers apart.
    case server(kind: String, account: String, item: String)
  }

  /// What is known about the sound itself. Only for files that have been read.
  public struct Format: Codable, Sendable, Hashable {
    public var codec: String?
    public var bitrate: Int?
    public var sampleRate: Int?
    public var bitDepth: Int?
    public var channels: Int?
  }

  public var id: String
  public var origin: Origin
  public var title: String
  public var artist = ""
  public var artistID: String?
  public var album = ""
  public var albumID: String?
  public var albumArtist: String?
  public var composer: String?
  public var genre: String?
  public var year: String?
  public var trackNumber: Int?
  public var discNumber: Int?
  /// In seconds.
  public var length: Double?
  public var artwork: URL?
  public var motionArtwork: URL?
  public var format: Format?
  public var isExplicit = false
  public var isAvailable = true
  public var added: Date?
  /// A Telegram song with no title in its tags, called after its file until it has been downloaded.
  public var isTitleFromFileName = false

  public init(id: String, origin: Origin, title: String) {
    self.id = id
    self.origin = origin
    self.title = title
  }

  /// Nil for what cannot be played, like an album.
  public init?(_ item: CatalogueItem) {
    guard let video = item.videoID else { return nil }
    self.init(id: item.id, origin: .youtube(video: video), title: item.title)
    artist = item.artist
    artistID = item.artistID
    album = item.album
    albumID = item.albumID
    length = item.duration.map { $0 / .seconds(1) }
    artwork = item.artwork
    isExplicit = item.isExplicit
    isAvailable = item.isAvailable
  }
}
