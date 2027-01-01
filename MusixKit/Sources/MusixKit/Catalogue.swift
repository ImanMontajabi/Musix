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

  /// What an album, a playlist or an artist has to show.
  public struct Page: Sendable, Hashable {
    public struct Section: Sendable, Hashable, Identifiable {
      /// Empty for the songs of an album or playlist.
      public var title: String
      public var items: [CatalogueItem]
      public var id: String { title }

      public init(title: String, items: [CatalogueItem]) {
        self.title = title
        self.items = items
      }
    }

    public var title: String
    public var artist = ""
    public var year = ""
    public var artwork: URL?
    public var sections: [Section]

    public init(title: String, sections: [Section]) {
      self.title = title
      self.sections = sections
    }
  }

  /// The page behind an album, playlist or artist. Nil for an item that has none.
  public func page(of item: CatalogueItem) async throws -> Page? {
    guard let id = item.browseID, [.album, .playlist, .artist].contains(item.kind) else { return nil }
    struct Request: Encodable {
      let op: String
      let id: String
      let limit = 500
    }
    struct Reply: Decodable {
      struct Shelf: Decodable {
        let title: String?
        let items: Lenient<CatalogueItem>
      }
      let title: String?
      let artist: String?
      let year: String?
      let art: String?
      let items: Lenient<CatalogueItem>?
      let sections: Lenient<Shelf>?
    }
    let reply: Reply = try await bridge.ask(Request(op: item.kind.rawValue, id: id))
    var page = Page(title: reply.title.flatMap { $0.isEmpty ? nil : $0 } ?? item.title, sections: [])
    page.artist = reply.artist ?? (item.kind == .album ? item.artist : "")
    page.year = reply.year ?? ""
    page.artwork = reply.art.flatMap { URL(string: $0) } ?? item.artwork
    if let items = reply.items?.elements, !items.isEmpty { page.sections.append(.init(title: "", items: items)) }
    for shelf in reply.sections?.elements ?? [] where !shelf.items.elements.isEmpty {
      page.sections.append(.init(title: shelf.title ?? "", items: shelf.items.elements))
    }
    return page
  }

  /// Where the sound of `video` can be had piece by piece. `refusals` is how many such addresses in a row were no good.
  func address(of video: String, refusals: Int) async throws -> StreamAddress {
    struct Request: Encodable {
      let op = "resolve"
      let id: String
      let refusals: Int
      let stream = true
      let quality = "standard"
      // The one YouTube has with an index, and without WebM, which macOS does not read.
      let playable = ["m4a"]
    }
    struct Reply: Decodable {
      let url: String
      let headers: [String: String]?
    }
    let reply: Reply = try await bridge.ask(Request(id: video, refusals: refusals), timeout: .seconds(75))
    guard let url = URL(string: reply.url), url.scheme == "https" || url.scheme == "http" else {
      throw StreamError.notStreamable
    }
    return StreamAddress(url: url, headers: reply.headers ?? [:])
  }

  /// Downloads the sound of `video` into `folder`, which must be empty and is the helper's to do with as it likes.
  func download(_ video: String, into folder: URL) async throws -> URL {
    struct Request: Encodable {
      let op = "buffer"
      let id: String
      let directory: String
      let quality = "standard"
      // AVAudioFile opens no WebM.
      let playable = ["m4a"]
      let maxBytes = SongStore.mostPerSong
    }
    struct Reply: Decodable { let file: String? }
    let reply: Reply = try await bridge.ask(
      Request(id: video, directory: folder.path(percentEncoded: false)), timeout: .seconds(300))
    guard let file = reply.file else { throw HelperError.tooLarge }
    return URL(filePath: file)
  }

  /// Starts the helper without using the network, to know that the Python that shipped works.
  public func checkHelper() async throws {
    struct Request: Encodable { let op = "local-lyrics" }
    struct Reply: Decodable { let lyrics: String }
    _ = try await bridge.ask(Request(), as: Reply.self)
  }
}
