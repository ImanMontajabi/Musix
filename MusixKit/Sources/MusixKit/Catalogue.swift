import Foundation

/// A song, album, artist or playlist as YouTube Music describes it.
public struct CatalogueItem: Sendable, Hashable, Identifiable {
  public enum Kind: String, Sendable { case song, video, album, artist, playlist, other }

  public var id: String
  public var kind: Kind
  public var title: String
  public var artist = ""
  public var artistID: String?
  public var album = ""
  public var albumID: String?
  /// The YouTube video behind a song, or nil for what is a page rather than a recording.
  public var videoID: String?
  /// The page of an album, artist or playlist.
  public var browseID: String?
  public var artwork: URL?
  public var duration: Duration?
  public var isExplicit = false
  public var isAvailable = true

  public init(id: String, kind: Kind, title: String) {
    self.id = id
    self.kind = kind
    self.title = title
  }
}

extension CatalogueItem: Decodable {
  private enum Key: String, CodingKey {
    case id, kind, title, artist, artistId, album, albumId, videoId, browseId, art, duration, seconds, explicit
    case available
  }

  /// Lenient, because the fields come from a web page's own data: only an item with no id is useless.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    func text(_ key: Key) -> String? {
      (try? values.decode(String.self, forKey: key)).flatMap { $0.isEmpty ? nil : $0 }
    }
    guard let id = text(.id) else {
      throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "an item without an id")
    }
    self.init(id: id, kind: text(.kind).map { Kind(rawValue: $0) ?? .other } ?? .other, title: text(.title) ?? "")
    artist = text(.artist) ?? ""
    artistID = text(.artistId)
    album = text(.album) ?? ""
    albumID = text(.albumId)
    videoID = text(.videoId)
    browseID = text(.browseId)
    artwork = text(.art).flatMap { URL(string: $0) }
    let seconds = (try? values.decode(Double.self, forKey: .seconds)) ?? 0
    duration = seconds > 0 ? .seconds(seconds) : text(.duration).flatMap(Self.duration)
    isExplicit = (try? values.decode(Bool.self, forKey: .explicit)) ?? false
    isAvailable = (try? values.decode(Bool.self, forKey: .available)) ?? true
  }

  /// "3:07" or "1:02:03", which is all some pages give.
  static func duration(_ text: String) -> Duration? {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
    guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
    return .seconds(parts.reduce(0) { $0 * 60 + $1! })
  }
}

/// A list in which an element that cannot be read is left out instead of taking the others with it.
struct Lenient<Element: Decodable & Sendable>: Decodable, Sendable {
  let elements: [Element]

  private struct Ignored: Decodable {}

  init(from decoder: any Decoder) throws {
    var list = try decoder.unkeyedContainer()
    var elements: [Element] = []
    while !list.isAtEnd {
      if let element = try? list.decode(Element.self) { elements.append(element) } else { _ = try list.decode(Ignored.self) }
    }
    self.elements = elements
  }
}

/// YouTube Music, by way of the helper.
public struct Catalogue: Sendable {
  public enum Filter: String, Sendable, CaseIterable { case songs, videos, albums, artists, playlists }

  private let bridge: HelperBridge

  public init(bridge: HelperBridge) { self.bridge = bridge }

  public func search(_ query: String, for filter: Filter? = nil, limit: Int = 30) async throws -> [CatalogueItem] {
    struct Request: Encodable {
      let op = "search"
      let query: String
      let filter: String?
      let limit: Int
    }
    struct Reply: Decodable { let items: Lenient<CatalogueItem> }
    let reply: Reply = try await bridge.ask(Request(query: query, filter: filter?.rawValue, limit: limit))
    return reply.items.elements
  }

  /// Starts the helper without using the network, to know that the Python that shipped works.
  public func checkHelper() async throws {
    struct Request: Encodable { let op = "local-lyrics" }
    struct Reply: Decodable { let lyrics: String }
    _ = try await bridge.ask(Request(), as: Reply.self)
  }
}
